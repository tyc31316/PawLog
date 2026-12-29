import CloudKit
import Foundation

/// 每筆資料在 iCloud 的名稱，同時決定它的種類。
enum SyncName: Hashable {
    case dog(UUID), event(UUID)
    /// 上次傳更新給主人的時間。和狗的資料分開，兩人同時編輯也不會互相蓋掉。
    case update(UUID)
    case photo(String)

    init?(_ text: String) {
        if Self.isPhoto(text) { self = .photo(text); return }
        let parts = text.split(separator: "-", maxSplits: 1)
        guard parts.count == 2, let id = UUID(uuidString: String(parts[1])) else { return nil }
        switch parts[0] {
        case "dog": self = .dog(id)
        case "event": self = .event(id)
        case "update": self = .update(id)
        default: return nil
        }
    }

    var text: String {
        switch self {
        case .dog(let id): "dog-\(id)"
        case .event(let id): "event-\(id)"
        case .update(let id): "update-\(id)"
        case .photo(let file): file
        }
    }

    var recordType: String {
        switch self {
        case .dog: "Dog"
        case .event: "CareEvent"
        case .update: "OwnerUpdate"
        case .photo: "ReferencePhoto"
        }
    }

    /// 檔名來自另一台手機，先檢查格式再拿來當路徑。
    static func isPhoto(_ name: String) -> Bool { name.wholeMatch(of: #/ref-[0-9A-Fa-f-]{36}\.jpg/#) != nil }
}

/// 存在 data.json 裡的同步進度；和資料一起寫入，才不會只存到一半。
struct SyncState: Codable {
    struct Change: Codable, Equatable {
        var modified: Date
        var deleted = false
    }

    /// 共用資料的擁有者；nil 代表資料在自己的 iCloud。
    var zoneOwner: String?
    var engine: CKSyncEngine.State.Serialization?
    /// 還沒上傳的變更，以 iCloud 名稱為鍵。
    var dirty: [String: Change] = [:]
    /// CloudKit 用來判斷版本衝突的資訊。
    var systemFields: [String: Data] = [:]
    /// 比狗先收到的更新時間，等狗的資料到了再用。
    var waitingUpdates: [UUID: Date] = [:]

    var zoneID: CKRecordZone.ID { .init(zoneName: Self.zoneName, ownerName: zoneOwner ?? CKCurrentUserDefaultName) }
    static let zoneName = "PawLog"
}

/// 資料和 iCloud 紀錄之間的轉換與合併。較晚修改的為準，刪除永遠優先。
extension Store {
    /// 準備要上傳的紀錄；資料已經不在時回傳 nil。
    func record(for text: String) -> CKRecord? {
        guard let cloud, let change = cloud.dirty[text], !change.deleted, let name = SyncName(text) else { return nil }
        let record = cloud.systemFields[text].flatMap(Self.decodeSystemFields)
            ?? CKRecord(recordType: name.recordType, recordID: .init(recordName: text, zoneID: cloud.zoneID))
        let encoder = JSONEncoder()
        switch name {
        case .dog(let id):
            guard var dog = dog(id) else { return nil }
            dog.lastUpdate = nil
            record["body"] = try? encoder.encode(dog)
        case .event(let id):
            guard let event = event(id) else { return nil }
            record["body"] = try? encoder.encode(event)
        case .update(let id):
            guard let date = dog(id)?.lastUpdate else { return nil }
            record["date"] = date
        case .photo(let file):
            let url = referenceURL(file)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            record["image"] = CKAsset(fileURL: url)
        }
        record["modified"] = change.modified
        return record
    }

    /// 套用 iCloud 上的版本；本機有更晚的修改或已刪除時保留本機的。
    func receive(_ records: [CKRecord]) {
        changeCloudData { data, cloud in
            for record in records {
                let text = record.recordID.recordName
                guard let name = SyncName(text), name.recordType == record.recordType else { continue }
                cloud.systemFields[text] = Self.encodeSystemFields(record)
                if let mine = cloud.dirty[text] {
                    if mine.deleted || mine.modified > (record["modified"] as? Date ?? .distantPast) { continue }
                    cloud.dirty[text] = nil
                }
                apply(record, name, &data, &cloud)
            }
        }
    }

    private func apply(_ record: CKRecord, _ name: SyncName, _ data: inout Snapshot, _ cloud: inout SyncState) {
        let body = record["body"] as? Data
        switch name {
        case .dog(let id):
            guard var dog = body.flatMap({ try? JSONDecoder().decode(Dog.self, from: $0) }), dog.id == id else { return }
            dog.referenceFiles = dog.referenceFiles.filter(SyncName.isPhoto)
            if let i = data.dogs.firstIndex(where: { $0.id == id }) {
                for file in Set(data.dogs[i].referenceFiles).subtracting(dog.referenceFiles) { removeReference(file) }
                dog.lastUpdate = data.dogs[i].lastUpdate
                data.dogs[i] = dog
            } else {
                dog.lastUpdate = cloud.waitingUpdates.removeValue(forKey: id)
                data.dogs.append(dog)
            }
        case .event(let id):
            // 紀錄可能比狗先到，所以先存起來。
            guard let event = body.flatMap({ try? JSONDecoder().decode(CareEvent.self, from: $0) }), event.id == id else { return }
            data.events.removeAll { $0.id == id }
            data.events.append(event)
        case .update(let id):
            guard let date = record["date"] as? Date else { return }
            if let i = data.dogs.firstIndex(where: { $0.id == id }) { data.dogs[i].lastUpdate = date }
            else { cloud.waitingUpdates[id] = date }
        case .photo(let file):
            guard let source = (record["image"] as? CKAsset)?.fileURL, let jpeg = try? Data(contentsOf: source) else { return }
            do {
                try jpeg.write(to: referenceURL(file), options: .atomic)
                photoVersion += 1
            } catch { errorMessage = "無法儲存同步的照片：\(error.localizedDescription)" }
        }
    }

    /// 另一台刪掉的資料，這台也刪掉。
    func receiveDeletions(_ names: [String]) {
        changeCloudData { data, cloud in
            for text in names {
                cloud.systemFields[text] = nil
                cloud.dirty[text] = nil
                switch SyncName(text) {
                case .dog(let id):
                    data.dogs.first { $0.id == id }?.referenceFiles.forEach(removeReference)
                    data.forget(id)
                case .event(let id): data.events.removeAll { $0.id == id }
                case .photo(let file): removeReference(file)
                case .update(let id): cloud.waitingUpdates[id] = nil
                case nil: break
                }
            }
        }
    }

    /// 上傳成功。上傳途中又改過的項目會留著，下次再送。
    func didSave(_ records: [CKRecord]) {
        changeCloudData { _, cloud in
            for record in records {
                let text = record.recordID.recordName
                cloud.systemFields[text] = Self.encodeSystemFields(record)
                if let mine = cloud.dirty[text], !mine.deleted, mine.modified == record["modified"] as? Date {
                    cloud.dirty[text] = nil
                }
            }
        }
    }

    /// 還沒上傳就被刪掉的資料，不用再送。
    func dropMissing(_ text: String) {
        changeCloudData { _, cloud in
            if cloud.dirty[text]?.deleted == false { cloud.dirty[text] = nil }
        }
    }

    static func encodeSystemFields(_ record: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        return coder.encodedData
    }

    private static func decodeSystemFields(_ data: Data) -> CKRecord? {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        coder.requiresSecureCoding = true
        defer { coder.finishDecoding() }
        return CKRecord(coder: coder)
    }
}

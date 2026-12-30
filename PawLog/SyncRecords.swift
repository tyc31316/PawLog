import CloudKit
import Foundation

/// The name of each item in iCloud, which also determines its type.
enum SyncName: Hashable {
    case dog(UUID), event(UUID)
    /// When the owner was last sent an update. Kept apart from the dog's data so simultaneous edits don't overwrite each other.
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

    /// File names come from the other phone, so check the format before using one as a path.
    static func isPhoto(_ name: String) -> Bool { name.wholeMatch(of: #/ref-[0-9A-Fa-f-]{36}\.jpg/#) != nil }
}

/// Sync progress stored in data.json; written together with the data so a save is never half done.
struct SyncState: Codable {
    struct Change: Codable, Equatable {
        var modified: Date
        var deleted = false
    }

    /// The owner of the shared data; nil means the data is in your own iCloud.
    var zoneOwner: String?
    var engine: CKSyncEngine.State.Serialization?
    /// Changes not uploaded yet, keyed by iCloud name.
    var dirty: [String: Change] = [:]
    /// Information CloudKit uses to detect version conflicts.
    var systemFields: [String: Data] = [:]
    /// Update times that arrived before their dog; applied once the dog's data arrives.
    var waitingUpdates: [UUID: Date] = [:]

    var zoneID: CKRecordZone.ID { .init(zoneName: Self.zoneName, ownerName: zoneOwner ?? CKCurrentUserDefaultName) }
    static let zoneName = "PawLog"
}

/// Converts and merges between local data and iCloud records. The later edit wins; deletion always takes priority.
extension Store {
    /// Prepares a record for upload; returns nil if the data no longer exists.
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
            // No date means the dog's first update was undone.
            guard let dog = dog(id) else { return nil }
            record["date"] = dog.lastUpdate
        case .photo(let file):
            let url = referenceURL(file)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            record["image"] = CKAsset(fileURL: url)
        }
        record["modified"] = change.modified
        return record
    }

    /// Applies versions from iCloud; keeps the local one if it was edited later or deleted.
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
            // An event may arrive before its dog, so store it now.
            guard let event = body.flatMap({ try? JSONDecoder().decode(CareEvent.self, from: $0) }), event.id == id else { return }
            data.events.removeAll { $0.id == id }
            data.events.append(event)
        case .update(let id):
            let date = record["date"] as? Date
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

    /// Data deleted on the other phone is deleted here too.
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

    /// Upload succeeded. Items changed again during the upload stay queued for next time.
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

    /// Data deleted before it was uploaded no longer needs to be sent.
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

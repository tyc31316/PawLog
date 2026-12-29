import Foundation

@MainActor
final class Store: ObservableObject {
    struct Snapshot: Codable {
        var dogs: [Dog] = []
        var events: [CareEvent] = []
        /// 你確認過的照片歸屬：照片 ID → 狗的 ID。
        var confirmed: [String: Set<UUID>] = [:]
        /// 沒開啟 iCloud 同步時是 nil；舊版的檔案也沒有這一項。
        var cloud: SyncState?

        mutating func forget(_ dogID: UUID) {
            dogs.removeAll { $0.id == dogID }
            events.removeAll { $0.dogID == dogID }
            confirmed = confirmed.mapValues { $0.subtracting([dogID]) }.filter { !$0.value.isEmpty }
        }
    }

    @Published private var data = Snapshot()
    @Published var errorMessage: String?
    /// 收到新的參考照片時加一，讓畫面重新讀圖。
    @Published var photoVersion = 0
    /// 本機有變更要上傳時呼叫。
    var onLocalChange: () -> Void = {}
    private var needsUpload = false
    private let folder: URL
    private var file: URL { folder.appendingPathComponent("data.json") }
    /// 讀檔失敗時停止寫入，避免用空資料蓋掉原本的紀錄。
    private(set) var canSave = true

    var dogs: [Dog] { data.dogs }
    var confirmed: [String: Set<UUID>] { data.confirmed }
    var cloud: SyncState? { data.cloud }

    init(folder: URL = URL.applicationSupportDirectory.appendingPathComponent("PawLog")) {
        self.folder = folder
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: file.path) {
                data = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: file))
            }
        } catch {
            canSave = false
            errorMessage = "讀取紀錄失敗，為保護原資料，這次的變更不會儲存：\(error.localizedDescription)"
        }
    }

    func dog(_ id: UUID) -> Dog? { data.dogs.first { $0.id == id } }

    func event(_ id: UUID) -> CareEvent? { data.events.first { $0.id == id } }

    func events(for id: UUID, since: Date? = nil) -> [CareEvent] {
        data.events.filter { $0.dogID == id && (since == nil || $0.date > since!) }.sorted { $0.date > $1.date }
    }

    func save(_ dog: Dog) {
        var dog = dog
        var oldFiles: Set<String> = []
        if let i = data.dogs.firstIndex(where: { $0.id == dog.id }) {
            oldFiles = Set(data.dogs[i].referenceFiles)
            // 編輯畫面開著時，另一台可能已經傳過更新，不要用舊的時間蓋掉。
            dog.lastUpdate = data.dogs[i].lastUpdate
            data.dogs[i] = dog
        } else {
            data.dogs.append(dog)
        }
        for file in oldFiles.subtracting(dog.referenceFiles) {
            removeReference(file)
            mark(.photo(file), deleted: true)
        }
        for file in Set(dog.referenceFiles).subtracting(oldFiles) { mark(.photo(file)) }
        mark(.dog(dog.id))
        persist()
    }

    func delete(_ dog: Dog) {
        // 編輯畫面的照片清單可能改過，連同已儲存的一起刪。
        for file in Set(dog.referenceFiles).union(self.dog(dog.id)?.referenceFiles ?? []) {
            removeReference(file)
            mark(.photo(file), deleted: true)
        }
        for event in data.events where event.dogID == dog.id { mark(.event(event.id), deleted: true) }
        mark(.update(dog.id), deleted: true)
        mark(.dog(dog.id), deleted: true)
        data.forget(dog.id)
        persist()
    }

    func add(_ event: CareEvent) {
        data.events.append(event)
        mark(.event(event.id))
        persist()
    }

    func delete(_ event: CareEvent) {
        data.events.removeAll { $0.id == event.id }
        mark(.event(event.id), deleted: true)
        persist()
    }

    /// 完成一次更新：記住照片歸屬並重設計時器。
    /// date 是開始準備更新的時間，不是按下完成的時間；之後的照片和紀錄才會留到下次。
    func finishUpdate(dogID: UUID, assignments: [String: Set<UUID>], at date: Date) {
        data.confirmed.merge(assignments) { _, new in new }
        if let i = data.dogs.firstIndex(where: { $0.id == dogID }) {
            data.dogs[i].lastUpdate = date
            mark(.update(dogID), modified: date)
        }
        persist()
    }

    func referenceURL(_ name: String) -> URL { folder.appendingPathComponent(name) }

    func writeReference(_ jpeg: Data) throws -> String {
        let name = "ref-\(UUID().uuidString).jpg"
        try jpeg.write(to: referenceURL(name), options: .atomic)
        return name
    }

    func removeReference(_ name: String) { try? FileManager.default.removeItem(at: referenceURL(name)) }

    // MARK: - iCloud 同步

    /// 開始同步，並排入這台手機的全部資料。時間設成最早，所以不會蓋掉 iCloud 上已有的版本。
    func startCloud(zoneOwner: String?) {
        data.cloud = SyncState(zoneOwner: zoneOwner)
        let earliest = Date(timeIntervalSinceReferenceDate: 0)
        for dog in data.dogs {
            mark(.dog(dog.id), modified: earliest)
            if let last = dog.lastUpdate { mark(.update(dog.id), modified: last) }
            for file in dog.referenceFiles { mark(.photo(file), modified: earliest) }
        }
        for event in data.events { mark(.event(event.id), modified: earliest) }
        persist()
    }

    /// 停止同步；這台手機的資料保留。
    func stopCloud() {
        data.cloud = nil
        persist()
    }

    /// 修改同步進度和資料，並一起存檔。
    func changeCloudData(_ change: (inout Snapshot, inout SyncState) -> Void) {
        var copy = data
        guard var cloud = copy.cloud else { return }
        change(&copy, &cloud)
        copy.cloud = cloud
        data = copy
        persist()
    }

    private func mark(_ name: SyncName, modified: Date = .now, deleted: Bool = false) {
        guard data.cloud != nil else { return }
        data.cloud?.dirty[name.text] = .init(modified: modified, deleted: deleted)
        needsUpload = true
    }

    private func persist() {
        defer {
            if needsUpload {
                needsUpload = false
                onLocalChange()
            }
        }
        guard canSave else { return }
        do { try JSONEncoder().encode(data).write(to: file, options: .atomic) }
        catch { errorMessage = "儲存失敗：\(error.localizedDescription)" }
    }
}

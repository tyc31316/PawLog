import Foundation

@MainActor
final class Store: ObservableObject {
    /// An update handed to Rover that you haven't confirmed as sent yet. Stays on this phone.
    struct PendingUpdate: Codable, Equatable {
        var dogID: UUID
        var assignments: [String: Set<UUID>]
        /// When preparation of the update began.
        var date: Date
    }

    struct Snapshot: Codable {
        var dogs: [Dog] = []
        var events: [CareEvent] = []
        /// Photo assignments you confirmed: photo ID → dog IDs.
        var confirmed: [String: Set<UUID>] = [:]
        /// Saved so the question survives if iOS closes the app while Rover is open.
        var pending: PendingUpdate?
        /// Photos you chose not to clean up, so they are not preselected again. nil in files from older versions.
        var kept: Set<String>?
        /// Days you take no dogs. nil in files from older versions.
        var daysOff: Set<DayOff>?
        /// nil when sync is off; files from older versions don't have this field either.
        var cloud: SyncState?
        /// nil in files from before ownUpdate was kept.
        var tracksOwnUpdates: Bool? = true

        mutating func forget(_ dogID: UUID) {
            dogs.removeAll { $0.id == dogID }
            events.removeAll { $0.dogID == dogID }
            if pending?.dogID == dogID { pending = nil }
            confirmed = confirmed.mapValues { $0.subtracting([dogID]) }.filter { !$0.value.isEmpty }
        }
    }

    @Published private var data = Snapshot()
    @Published var errorMessage: String?
    /// Incremented when a new reference photo arrives, so views reload the image.
    @Published var photoVersion = 0
    private struct Mark { var date: Date, previous: Date?, previousOwn: Date? }
    /// The latest markUpdated of each dog, for undo; forgotten when the app closes.
    @Published private var marks: [UUID: Mark] = [:]
    static let undoWindow: TimeInterval = 5 * 60
    /// Called when there are local changes to upload.
    var onLocalChange: () -> Void = {}
    private var needsUpload = false
    private let folder: URL
    private var file: URL { folder.appendingPathComponent("data.json") }
    /// Stop writing if the file couldn't be read, so empty data never overwrites the original records.
    private(set) var canSave = true

    var dogs: [Dog] { data.dogs }
    var confirmed: [String: Set<UUID>] { data.confirmed }
    var pending: PendingUpdate? { data.pending }
    var kept: Set<String> { data.kept ?? [] }
    var daysOff: Set<DayOff> { data.daysOff ?? [] }
    var cloud: SyncState? { data.cloud }

    init(folder: URL = URL.applicationSupportDirectory.appendingPathComponent("PawLog")) {
        self.folder = folder
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: file.path) {
                data = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: file))
                if data.tracksOwnUpdates == nil {
                    // Older versions didn't record which phone sent the last update, so continue from there.
                    for i in data.dogs.indices { data.dogs[i].ownUpdate = data.dogs[i].lastUpdate }
                    data.tracksOwnUpdates = true
                }
                if data.cloud != nil, data.cloud?.knowsDaysOff == nil {
                    // Older versions passed over the days off they received, so ask for everything once more.
                    data.cloud?.cursor = nil
                    data.cloud?.recent = [:]
                    data.cloud?.knowsDaysOff = true
                }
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
        dog.cancelVisits(on: daysOff)
        var oldFiles: Set<String> = []
        if let i = data.dogs.firstIndex(where: { $0.id == dog.id }) {
            oldFiles = Set(data.dogs[i].referenceFiles)
            // The other phone may have sent an update while the edit screen was open; don't overwrite it with the old time.
            dog.lastUpdate = data.dogs[i].lastUpdate
            dog.ownUpdate = data.dogs[i].ownUpdate
            // New dates replace an end set by hand.
            if dog.hasOtherDates(than: data.dogs[i]) { dog.endedAt = nil }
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
        // The edit screen's photo list may have changed, so delete the saved photos as well.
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

    /// Marks days on which you take no dogs, and cancels the visits of weekly dogs on them.
    func addDaysOff(_ days: Set<DayOff>) {
        let new = days.subtracting(daysOff)
        data.daysOff = daysOff.union(new)
        for day in new { mark(.dayOff(day)) }
        changeDogs { $0.cancelVisits(on: days) }
        persist()
    }

    /// Takes dogs on these days again. Weekly dogs only come back if their visits are restored too.
    func removeDaysOff(_ days: Set<DayOff>, restoringVisits: Bool) {
        let removed = days.intersection(daysOff)
        data.daysOff = daysOff.subtracting(removed)
        for day in removed { mark(.dayOff(day)) }
        if restoringVisits {
            changeDogs { dog in
                for day in dog.canceledVisits(among: removed) {
                    if let date = day.date() { dog.setSkipped(false, on: date) }
                }
            }
        }
        persist()
    }

    private func changeDogs(_ change: (inout Dog) -> Void) {
        for i in data.dogs.indices {
            let old = data.dogs[i]
            change(&data.dogs[i])
            if data.dogs[i] != old { mark(.dog(old.id)) }
        }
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

    /// Completes an update: remembers photo assignments and resets the timer.
    /// date is when preparation of the update began, not when it was marked done, so later photos and events are kept for next time.
    func finishUpdate(dogID: UUID, assignments: [String: Set<UUID>], at date: Date) {
        data.confirmed.merge(assignments) { _, new in new }
        if let i = data.dogs.firstIndex(where: { $0.id == dogID }) {
            // The other phone may have sent a newer update before this one was confirmed; never move either time back.
            data.dogs[i].ownUpdate = max(date, data.dogs[i].ownUpdate ?? .distantPast)
            if date > data.dogs[i].lastUpdate ?? .distantPast {
                data.dogs[i].lastUpdate = date
                mark(.update(dogID), modified: date)
            }
        }
        persist()
    }

    /// Remembers which dogs are in a photo, as chosen by hand.
    func setTags(_ dogs: Set<UUID>, on photoID: String) {
        data.confirmed[photoID] = dogs
        persist()
    }

    func setKept(_ photos: Set<String>, notKept: Set<String>) {
        data.kept = kept.union(photos).subtracting(notKept)
        persist()
    }

    /// Records an update sent without the update screen, as of now.
    func markUpdated(_ dogID: UUID) {
        let previous = dog(dogID), now = Date.now
        finishUpdate(dogID: dogID, assignments: [:], at: now)
        marks[dogID] = Mark(date: now, previous: previous?.lastUpdate, previousOwn: previous?.ownUpdate)
    }

    /// Whether the last update came from markUpdated moments ago and nothing has replaced it since.
    func canUndoMark(_ dogID: UUID, now: Date = .now) -> Bool {
        guard let mark = marks[dogID] else { return false }
        return dog(dogID)?.lastUpdate == mark.date && now.timeIntervalSince(mark.date) < Self.undoWindow
    }

    func undoMark(_ dogID: UUID) {
        guard canUndoMark(dogID), let mark = marks[dogID], let i = data.dogs.firstIndex(where: { $0.id == dogID }) else { return }
        marks[dogID] = nil
        data.dogs[i].lastUpdate = mark.previous
        data.dogs[i].ownUpdate = mark.previousOwn
        self.mark(.update(dogID))
        persist()
    }

    /// Ends the stay now. The dates are kept, so it can be resumed.
    func endStay(_ dogID: UUID) { setEnd(.now, of: dogID) }

    func resumeStay(_ dogID: UUID) { setEnd(nil, of: dogID) }

    private func setEnd(_ date: Date?, of dogID: UUID) {
        guard let i = data.dogs.firstIndex(where: { $0.id == dogID }) else { return }
        data.dogs[i].endedAt = date
        mark(.dog(dogID))
        persist()
    }

    /// Remembers an update that is about to be sent in Rover, until it is confirmed or discarded.
    func setPending(_ update: PendingUpdate) {
        data.pending = update
        persist()
    }

    func confirmPending() {
        guard let update = data.pending else { return }
        data.pending = nil
        finishUpdate(dogID: update.dogID, assignments: update.assignments, at: update.date)
    }

    func discardPending() {
        guard data.pending != nil else { return }
        data.pending = nil
        persist()
    }

    func referenceURL(_ name: String) -> URL { folder.appendingPathComponent(name) }

    func writeReference(_ jpeg: Data) throws -> String {
        let name = "ref-\(UUID().uuidString).jpg"
        try jpeg.write(to: referenceURL(name), options: .atomic)
        return name
    }

    func removeReference(_ name: String) { try? FileManager.default.removeItem(at: referenceURL(name)) }

    // MARK: - Sync

    /// Starts syncing and queues all data on this phone. Uses the earliest time so it never overwrites versions already on the server.
    func startCloud() {
        data.cloud = SyncState()
        let earliest = Date(timeIntervalSinceReferenceDate: 0)
        for dog in data.dogs {
            mark(.dog(dog.id), modified: earliest)
            if let last = dog.lastUpdate { mark(.update(dog.id), modified: last) }
            for file in dog.referenceFiles { mark(.photo(file), modified: earliest) }
        }
        for event in data.events { mark(.event(event.id), modified: earliest) }
        for day in daysOff { mark(.dayOff(day), modified: earliest) }
        persist()
    }

    /// Stops syncing; the data on this phone is kept.
    func stopCloud() {
        data.cloud = nil
        persist()
    }

    /// Changes the sync progress and the data, and saves them together.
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

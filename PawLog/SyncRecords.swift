import Foundation

/// The name of each item on the server, which also determines its type.
enum SyncName: Hashable {
    case dog(UUID), event(UUID)
    /// When the owner was last sent an update. Kept apart from the dog's data so simultaneous edits don't overwrite each other.
    case update(UUID)
    case photo(String)
    /// Whether you take no dogs on that day. The name contains the day, so both phones use the same item.
    /// Never marked as deleted when the day is taken back, because deletion would win over choosing the day again.
    case dayOff(DayOff)

    init?(_ text: String) {
        if Self.isPhoto(text) { self = .photo(text); return }
        let parts = text.split(separator: "-", maxSplits: 1)
        if parts.count == 2, parts[0] == "dayoff", let day = DayOff(text: String(parts[1])) { self = .dayOff(day); return }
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
        case .dayOff(let day): "dayoff-\(day.text)"
        }
    }

    /// File names come from the other phone, so check the format before using one as a path.
    static func isPhoto(_ name: String) -> Bool { name.wholeMatch(of: #/ref-[0-9A-Fa-f-]{36}\.jpg/#) != nil }
}

/// One item as stored on the server.
struct SyncItem: Equatable {
    var name: String
    /// When it was edited, by the clock of the phone that edited it. Decides which edit wins.
    var modified: Date
    /// Deleted items stay on the server without their content, so a phone that was offline for long still learns about it.
    var deleted = false
    /// The dog or event as JSON, or true or false for a day off.
    var body: Data?
    /// The time of an update; nil means the dog's first update was undone.
    var date: Date?
    /// Left out when listing changes, because photos are large.
    var image: Data?
    /// When the server stored this version. nil until then.
    var stored: ServerTime?

    /// Whether the server's version is kept instead of this one. The later edit wins; deletion always takes priority.
    func loses(to server: SyncItem) -> Bool {
        if server.deleted { return true }
        return !deleted && modified <= server.modified
    }
}

/// A server time with its original text, which is more exact than a Date.
struct ServerTime: Codable, Equatable {
    var text: String
    var date: Date
}

/// The shared data on the server; checks can substitute a fake.
protocol SyncServer: Sendable {
    /// Items stored at or after that time, oldest first and without images. nil lists everything.
    func changes(since: Date?) async throws -> [SyncItem]
    func image(_ name: String) async throws -> Data?
    /// Stores the item. If the server's version wins, nothing is stored and that version is returned.
    func push(_ item: SyncItem) async throws -> SyncItem?
}

/// Sync progress stored in data.json; written together with the data so a save is never half done.
struct SyncState: Codable {
    struct Change: Codable, Equatable {
        var modified: Date
        var deleted = false
    }

    /// Changes not uploaded yet, keyed by item name.
    var dirty: [String: Change] = [:]
    /// Update times that arrived before their dog; applied once the dog's data arrives.
    var waitingUpdates: [UUID: Date] = [:]
    /// The latest server time received so far.
    var cursor: Date?
    /// The versions received around the cursor, so asking for them again changes nothing.
    var recent: [String: ServerTime] = [:]
    /// nil if saved by a version that passed over days off.
    var knowsDaysOff: Bool? = true

    /// A write can become visible slightly after one with a later time, so always ask again for the last few minutes.
    static let overlap: TimeInterval = 5 * 60
}

/// Converts and merges between local data and the server.
extension Store {
    /// Receives changes, then uploads local ones. Safe to stop at any point; the rest is done next time.
    func exchange(with server: SyncServer) async throws {
        guard let start = cloud else { return }
        let listed = try await server.changes(since: start.cursor?.addingTimeInterval(-SyncState.overlap))
        try Task.checkCancellation()
        var items = listed.filter { $0.stored == nil || cloud?.recent[$0.name] != $0.stored }
        for i in items.indices where needsImage(items[i]) {
            items[i].image = try await server.image(items[i].name)
            try Task.checkCancellation()
        }
        if !items.isEmpty { receive(items, isListing: true) }

        var problem: Error?
        // Photos go first, so the other phone never sees a dog whose photos are still missing.
        for name in (cloud?.dirty.keys.sorted { (SyncName.isPhoto($0) ? 0 : 1, $0) < (SyncName.isPhoto($1) ? 0 : 1, $1) }) ?? [] {
            guard let item = item(for: name) else { dropMissing(name); continue }
            do {
                let winner = try await server.push(item)
                try Task.checkCancellation()
                if let winner { receive([winner]) } else { didSave(item) }
            } catch let error as SyncItemError {
                // Only this item is affected, so it must not hold up the others.
                problem = error
            }
        }
        if let problem { throw problem }
    }

    private func needsImage(_ item: SyncItem) -> Bool {
        guard case .photo(let file) = SyncName(item.name), !item.deleted, cloud?.dirty[item.name] == nil else { return false }
        return !FileManager.default.fileExists(atPath: referenceURL(file).path)
    }

    /// Prepares an item for upload; returns nil if the data no longer exists.
    func item(for text: String) -> SyncItem? {
        guard let change = cloud?.dirty[text], let name = SyncName(text) else { return nil }
        var item = SyncItem(name: text, modified: change.modified, deleted: change.deleted)
        if change.deleted { return item }
        let encoder = JSONEncoder()
        switch name {
        case .dog(let id):
            guard var dog = dog(id) else { return nil }
            dog.lastUpdate = nil
            dog.ownUpdate = nil
            item.body = try? encoder.encode(dog)
        case .event(let id):
            guard let event = event(id) else { return nil }
            item.body = try? encoder.encode(event)
        case .update(let id):
            guard let dog = dog(id) else { return nil }
            item.date = dog.lastUpdate
        case .photo(let file):
            guard let jpeg = try? Data(contentsOf: referenceURL(file)) else { return nil }
            item.image = jpeg
        case .dayOff(let day):
            item.body = try? encoder.encode(daysOff.contains(day))
        }
        return item
    }

    /// Applies versions from the server; keeps the local one if it was edited later.
    /// isListing is true for the result of asking for changes, which moves the cursor.
    func receive(_ items: [SyncItem], isListing: Bool = false) {
        changeCloudData { data, cloud in
            for item in items {
                if let stored = item.stored {
                    cloud.recent[item.name] = stored
                    if isListing { cloud.cursor = max(cloud.cursor ?? .distantPast, stored.date) }
                }
                guard let name = SyncName(item.name) else { continue }
                if let mine = cloud.dirty[item.name] {
                    if !SyncItem(name: item.name, modified: mine.modified, deleted: mine.deleted).loses(to: item) { continue }
                    cloud.dirty[item.name] = nil
                }
                if item.deleted { delete(name, &data, &cloud) } else { apply(item, name, &data, &cloud) }
            }
            // One phone may add a weekly dog while the other takes the day off. Both phones come to the same result,
            // so it isn't uploaded; that could overwrite a later edit of the dog that hasn't arrived yet.
            for i in data.dogs.indices { data.dogs[i].cancelVisits(on: data.daysOff ?? []) }
            if let cursor = cloud.cursor {
                cloud.recent = cloud.recent.filter { $0.value.date >= cursor.addingTimeInterval(-SyncState.overlap) }
            }
        }
    }

    private func apply(_ item: SyncItem, _ name: SyncName, _ data: inout Snapshot, _ cloud: inout SyncState) {
        switch name {
        case .dog(let id):
            guard var dog = item.body.flatMap({ try? JSONDecoder().decode(Dog.self, from: $0) }), dog.id == id else { return }
            dog.referenceFiles = dog.referenceFiles.filter(SyncName.isPhoto)
            if let i = data.dogs.firstIndex(where: { $0.id == id }) {
                for file in Set(data.dogs[i].referenceFiles).subtracting(dog.referenceFiles) { removeReference(file) }
                dog.lastUpdate = data.dogs[i].lastUpdate
                dog.ownUpdate = data.dogs[i].ownUpdate
                data.dogs[i] = dog
            } else {
                dog.lastUpdate = cloud.waitingUpdates.removeValue(forKey: id)
                dog.ownUpdate = nil
                data.dogs.append(dog)
            }
        case .event(let id):
            // An event may arrive before its dog, so store it now.
            guard let event = item.body.flatMap({ try? JSONDecoder().decode(CareEvent.self, from: $0) }), event.id == id else { return }
            data.events.removeAll { $0.id == id }
            data.events.append(event)
        case .update(let id):
            if let i = data.dogs.firstIndex(where: { $0.id == id }) { data.dogs[i].lastUpdate = item.date }
            else { cloud.waitingUpdates[id] = item.date }
        case .photo(let file):
            guard let jpeg = item.image else { return }
            do {
                try jpeg.write(to: referenceURL(file), options: .atomic)
                photoVersion += 1
            } catch { errorMessage = "無法儲存同步的照片：\(error.localizedDescription)" }
        case .dayOff(let day):
            guard let isOff = item.body.flatMap({ try? JSONDecoder().decode(Bool.self, from: $0) }) else { return }
            var days = data.daysOff ?? []
            if isOff { days.insert(day) } else { days.remove(day) }
            data.daysOff = days
        }
    }

    /// Data deleted on the other phone is deleted here too.
    private func delete(_ name: SyncName, _ data: inout Snapshot, _ cloud: inout SyncState) {
        switch name {
        case .dog(let id):
            data.dogs.first { $0.id == id }?.referenceFiles.forEach(removeReference)
            data.forget(id)
        case .event(let id): data.events.removeAll { $0.id == id }
        case .photo(let file): removeReference(file)
        case .update(let id): cloud.waitingUpdates[id] = nil
        case .dayOff(let day): data.daysOff?.remove(day)
        }
    }

    /// Upload succeeded. An item changed again during the upload stays queued for next time.
    func didSave(_ item: SyncItem) {
        changeCloudData { _, cloud in
            if cloud.dirty[item.name] == .init(modified: item.modified, deleted: item.deleted) { cloud.dirty[item.name] = nil }
        }
    }

    /// Data deleted before it was uploaded no longer needs to be sent.
    private func dropMissing(_ text: String) {
        changeCloudData { _, cloud in cloud.dirty[text] = nil }
    }
}

/// The server refuses one item, for example because it is too large.
struct SyncItemError: Error {
    var name: String
    var message: String
}

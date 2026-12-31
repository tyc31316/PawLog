import Foundation

/// A photo or video that may be ready for the to-delete album.
struct CleanupPhoto: Identifiable {
    let id: String
    let date: Date
    /// nil for photos.
    var duration: TimeInterval?
    /// JPEG of the video frame that shows the dog best; nil for photos.
    var cover: Data?
    var isFavorite = false
    /// The most dogs seen at once.
    var dogCount = 0
    var suggestions: [Suggestion] = []
    var tags: Set<UUID> = []
    /// The tags were confirmed in an earlier update.
    var isConfirmed = false
    /// The tags were changed by hand on this screen.
    var isHandTagged = false
}

enum CleanupGroup: Equatable {
    case ready, unsure
    /// Dogs that still need an update after this photo was taken.
    case waiting(Set<UUID>)

    var isWaiting: Bool { if case .waiting = self { true } else { false } }
}

enum CleanupRules {
    /// Whether this dog no longer needs photos from that time: it was updated since, or its stay is over.
    static func isDone(_ dog: Dog, with date: Date, now: Date) -> Bool {
        if let last = dog.lastUpdate, last >= date { return true }
        return !dog.isStaying(at: now) && !dog.isUpcoming(at: now)
    }

    static func group(_ photo: CleanupPhoto, dogs: [Dog], now: Date) -> CleanupGroup {
        let tagged = dogs.filter { photo.tags.contains($0.id) }
        let waiting = tagged.filter { !isDone($0, with: photo.date, now: now) }
        if !waiting.isEmpty { return .waiting(Set(waiting.map(\.id))) }
        guard !tagged.isEmpty else { return .unsure }
        if photo.isHandTagged { return .ready }
        // Confirming a photo for one dog doesn't mean every dog in it was tagged.
        guard tagged.count >= photo.dogCount else { return .unsure }
        let clear = Set(photo.suggestions.filter(\.isClear).map(\.dogID))
        return photo.isConfirmed || photo.tags.isSubset(of: clear) ? .ready : .unsure
    }

    /// Whether a photo is worth examining: at least one dog that may be in it is done with it.
    /// Otherwise it is simply waiting for the next update.
    static func isRelevant(date: Date, possible: Set<UUID>, dogs: [Dog], now: Date) -> Bool {
        dogs.contains { possible.contains($0.id) && isDone($0, with: date, now: now) }
    }
}

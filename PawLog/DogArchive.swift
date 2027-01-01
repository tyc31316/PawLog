import Foundation

/// An earlier visit kept after the dog's dates were changed to later ones.
struct PastStay: Codable, Hashable {
    var first: DayOff
    var last: DayOff
}

/// One visit of a dog: a whole stay, or a single day of a weekly dog.
struct Visit: Identifiable, Equatable {
    enum State { case past, current, upcoming }

    /// The saved dog it belongs to; a dog that came several times can have several.
    var dogID: UUID
    /// The first and last day, as starts of days.
    var first: Date
    var last: Date
    var state: State
    /// Set if this visit only exists as a kept record.
    var kept: PastStay?
    var id: String { "\(dogID)-\(first.timeIntervalSinceReferenceDate)-\(last.timeIntervalSinceReferenceDate)-\(kept != nil)" }
}

extension Dog {
    /// The archive entry this dog belongs to. Dogs from older versions are entries of their own.
    var entryID: UUID { archiveID ?? id }

    /// All known visits, latest first. Of a weekly dog's coming visits only the next one is included. Empty for your own dog.
    func visits(at now: Date, calendar: Calendar = .current) -> [Visit] {
        guard !isMine else { return [] }
        var visits: [Visit] = []
        let today = calendar.startOfDay(for: now)
        if isWeekly {
            var day = calendar.startOfDay(for: stayStart)
            if let from = countedFrom?.date(calendar: calendar) { day = max(day, from) }
            while day <= today {
                if comes(on: day, calendar: calendar) {
                    let isHere = day == today && isStaying(at: now, calendar: calendar)
                    visits.append(Visit(dogID: id, first: day, last: day, state: isHere ? .current : .past))
                }
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
            if let next = nextVisit(after: now, calendar: calendar) {
                visits.append(Visit(dogID: id, first: next, last: next, state: .upcoming))
            }
        } else {
            let days = stayDays(calendar: calendar)
            visits.append(Visit(dogID: id, first: days.lowerBound, last: days.upperBound,
                                state: isStaying(at: now, calendar: calendar) ? .current : isUpcoming(at: now, calendar: calendar) ? .upcoming : .past))
        }
        for stay in Set(pastStays ?? []) {
            guard let first = stay.first.date(calendar: calendar), let last = stay.last.date(calendar: calendar), first <= last,
                  // The dates may have been changed back to cover it again.
                  !visits.contains(where: { $0.first <= first && last <= $0.last }) else { continue }
            visits.append(Visit(dogID: id, first: first, last: last, state: .past, kept: stay))
        }
        return visits.sorted { ($0.first, $0.last) > ($1.first, $1.last) }
    }

    /// Keeps the visits of the saved version that the new dates no longer show. Call on the new version before saving it.
    /// Changing the dates of a visit that isn't over, or so that they still overlap it, is taken as a correction.
    mutating func keepVisits(of old: Dog, now: Date, calendar: Calendar = .current) {
        guard !isMine, !old.isMine, hasOtherDates(than: old) else { return }
        let today = calendar.startOfDay(for: now), start = calendar.startOfDay(for: stayStart)
        var kept: [Visit] = []
        if old.isWeekly {
            let hadStopped = old.weeklyEnd.map { calendar.startOfDay(for: $0) < today } == true && weeklyEnd.map { $0 >= today } != false
            guard weekdays != old.weekdays || hadStopped || start >= today else { return }
            kept = old.visits(at: now, calendar: calendar).filter { $0.kept == nil && $0.first < today }
        } else {
            guard old.hasEnded(at: now, calendar: calendar), isWeekly || start > old.stayDays(calendar: calendar).upperBound else { return }
            kept = old.visits(at: now, calendar: calendar).filter { $0.kept == nil }
        }
        // The new weekdays say nothing about the time before the change.
        countedFrom = isWeekly ? DayOff(today, calendar: calendar) : nil
        let stays = Set(pastStays ?? []).union(kept.map { PastStay(first: DayOff($0.first, calendar: calendar), last: DayOff($0.last, calendar: calendar)) })
        pastStays = stays.isEmpty ? nil : stays.sorted { ($0.first, $0.last) < ($1.first, $1.last) }
    }

    /// Corrects the dates of one of its visits, without keeping the old ones.
    mutating func changeDates(of visit: Visit, from first: Date, through last: Date, calendar: Calendar = .current) {
        let newFirst = calendar.startOfDay(for: first), newLast = max(newFirst, calendar.startOfDay(for: last))
        guard visit.dogID == id, (newFirst, newLast) != (visit.first, visit.last) else { return }
        if visit.kept == nil, !isWeekly {
            if newFirst != visit.first { stayStart = first }
            // Without a new last day, a stay ended by hand stays ended.
            if newLast != visit.last {
                stayEnd = max(stayStart, last)
                endedAt = nil
            }
            return
        }
        // A day of a weekly dog becomes a visit of its own, because the schedule can't describe it.
        if visit.kept == nil { setSkipped(true, on: visit.first, calendar: calendar) }
        let stays = Set(pastStays ?? []).subtracting([visit.kept].compactMap { $0 })
            .union([PastStay(first: DayOff(newFirst, calendar: calendar), last: DayOff(newLast, calendar: calendar))])
        pastStays = stays.sorted { ($0.first, $0.last) < ($1.first, $1.last) }
    }

    /// Whether the archive can change the dates of the visit. Coming days of a weekly dog follow its schedule.
    func canChangeDates(of visit: Visit) -> Bool { !isWeekly || visit.state == .past }

    /// One saved dog for each real dog, in the same order. A dog that came several times would otherwise be compared with itself and listed repeatedly.
    /// Takes the one rated highest, then one that may be there at that time, then the latest.
    static func onePerEntry(_ dogs: [Dog], at date: Date, calendar: Calendar = .current, rating: (Dog) -> Int = { _ in 0 }) -> [Dog] {
        let best = Dictionary(grouping: dogs, by: \.entryID).compactMapValues { same in
            same.count == 1 ? same[0].id : same.max {
                let a = (rating($0), $0.mayAppear(at: date, calendar: calendar) ? 1 : 0, $0.stayStart)
                let b = (rating($1), $1.mayAppear(at: date, calendar: calendar) ? 1 : 0, $1.stayStart)
                return a < b
            }?.id
        }
        return dogs.filter { best[$0.entryID] == $0.id }
    }
}

/// A guest in the archive, with everything saved about it over all its visits.
struct ArchivedDog: Identifiable {
    let id: UUID
    /// The saved dogs that are this dog, latest first. Never empty.
    let dogs: [Dog]
    /// Latest first.
    let visits: [Visit]

    /// The name and settings as of the latest stay, with the latest reference photos there are.
    var profile: Dog {
        var dog = dogs[0]
        dog.referenceFiles = dogs.first { !$0.referenceFiles.isEmpty }?.referenceFiles ?? []
        return dog
    }

    var name: String { dogs[0].name }
    var visitCount: Int { visits.count { $0.state != .upcoming } }
    /// The latest visit that has begun.
    var lastVisit: Visit? { visits.first { $0.state != .upcoming } }
    var nextVisit: Visit? { visits.last { $0.state == .upcoming } }

    /// All guests, the ones with the latest visits first.
    static func all(_ dogs: [Dog], now: Date = .now, calendar: Calendar = .current) -> [ArchivedDog] {
        Dictionary(grouping: dogs.filter { !$0.isMine }, by: \.entryID).map { id, same in
            ArchivedDog(id: id, dogs: same.sorted { ($0.stayStart, $0.id.uuidString) > ($1.stayStart, $1.id.uuidString) },
                        visits: same.flatMap { $0.visits(at: now, calendar: calendar) }.sorted { ($0.first, $0.last) > ($1.first, $1.last) })
        }
        .sorted { ($0.visits.first?.first ?? .distantPast, $0.id.uuidString) > ($1.visits.first?.first ?? .distantPast, $1.id.uuidString) }
    }

    func hasSameName(as other: ArchivedDog) -> Bool {
        func plain(_ name: String) -> String {
            name.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
        }
        return id != other.id && !plain(name).isEmpty && plain(name) == plain(other.name)
    }

    /// The dog with what was saved about this one, except the dates. The photos must be copies, because each saved dog deletes its own.
    func filling(_ dog: Dog, photos: [String]) -> Dog {
        let profile = profile
        var dog = dog
        dog.archiveID = id
        dog.name = profile.name
        dog.breed = profile.breed
        dog.updateIntervalHours = profile.updateIntervalHours
        if !profile.careNotes.isEmpty { dog.careNotes = profile.careNotes }
        dog.referenceFiles = photos + dog.referenceFiles
        return dog
    }
}

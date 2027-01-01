import Foundation

struct Dog: Identifiable, Codable, Hashable {
    var id = UUID()
    var name = ""
    var breed = ""
    var careNotes = ""
    var stayStart = Calendar.current.startOfDay(for: .now)
    var stayEnd = Calendar.current.date(byAdding: .day, value: 3, to: .now) ?? .now
    var updateIntervalHours = 6
    /// The last update sent from either phone; drives the reminder.
    var lastUpdate: Date?
    /// The last update sent from this phone; decides which of its photos are new. Never synced, because photos stay on each phone.
    var ownUpdate: Date?
    /// File names of the reference photos; Store manages the actual files.
    var referenceFiles: [String] = []
    /// The calendar event this dog was added from; nil if added by hand. Files from older versions don't have this field.
    var calendarEventID: String?
    /// When you ended the stay by hand, before stayEnd; nil otherwise. Files from older versions don't have this field.
    var endedAt: Date?
    /// true for your own dog; use isMine to read it. Files from older versions don't have this field.
    var own: Bool?
    /// The days of the week the dog comes on, 1 for Sunday to 7 for Saturday; nil for a single stay.
    /// It then comes on those days from stayStart on, at that time of day, and stayEnd means nothing. Files from older versions don't have this field.
    var weekdays: Set<Int>?
    /// The last day a weekly dog may come; nil if it keeps coming. Files from older versions don't have this field.
    var weeklyEnd: Date?

    /// Whether the dog comes on fixed days every week instead of for a single stay.
    var isWeekly: Bool { weekdays != nil && !isMine }

    /// Your own dog lives with you: its stay dates mean nothing, it needs no updates, and its photos are never cleaned up.
    var isMine: Bool {
        get { own == true }
        set { own = newValue ? true : nil }
    }

    /// Whether the dog may be in a photo taken at that time.
    func mayAppear(at date: Date, calendar: Calendar = .current) -> Bool {
        isMine || isStaying(at: date, calendar: calendar)
    }

    /// Whether the date falls within the stay (the whole end day counts, unless you ended the stay earlier). Never true for your own dog.
    func isStaying(at date: Date, calendar: Calendar = .current) -> Bool {
        if let endedAt, date >= endedAt {
            // Sending a weekly dog home only ends that day; it comes back on the next one.
            guard isWeekly, !calendar.isDate(date, inSameDayAs: endedAt) else { return false }
        }
        return isPlanned(at: date, calendar: calendar)
    }

    /// Whether the stay would still be going on if you hadn't ended it by hand.
    func canResume(at date: Date, calendar: Calendar = .current) -> Bool {
        guard let endedAt, isPlanned(at: date, calendar: calendar) else { return false }
        return !isWeekly || calendar.isDate(date, inSameDayAs: endedAt)
    }

    private func isPlanned(at date: Date, calendar: Calendar) -> Bool {
        guard !isMine else { return false }
        if isWeekly { return comes(on: date, calendar: calendar) }
        let start = calendar.startOfDay(for: stayStart)
        let lastDay = calendar.startOfDay(for: stayEnd)
        guard let end = calendar.date(byAdding: .day, value: 1, to: lastDay) else { return false }
        return date >= start && date < end
    }

    /// Whether a weekly dog comes on the day of the date.
    func comes(on date: Date, calendar: Calendar = .current) -> Bool {
        guard isWeekly, let weekdays, date >= calendar.startOfDay(for: stayStart) else { return false }
        if let weeklyEnd, calendar.startOfDay(for: date) > weeklyEnd { return false }
        return weekdays.contains(calendar.component(.weekday, from: date))
    }

    /// The next day a weekly dog comes after the day of the date, as the start of the day; nil if it no longer comes.
    func nextVisit(after date: Date, calendar: Calendar = .current) -> Date? {
        guard isWeekly, let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date)) else { return nil }
        let first = max(tomorrow, calendar.startOfDay(for: stayStart))
        return (0..<7).lazy.compactMap { calendar.date(byAdding: .day, value: $0, to: first) }.first { comes(on: $0, calendar: calendar) }
    }

    /// Whether the dog has gone home since that time. Weekly visits on consecutive days count as one, because the dog may stay overnight.
    func hasLeft(since date: Date, now: Date, calendar: Calendar = .current) -> Bool {
        guard isWeekly else { return !isStaying(at: now, calendar: calendar) && !isUpcoming(at: now, calendar: calendar) }
        guard isStaying(at: now, calendar: calendar) else { return true }
        var day = calendar.startOfDay(for: now)
        while day > date {
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { return false }
            if !comes(on: previous, calendar: calendar) { return true }
            day = previous
        }
        return false
    }

    /// When the dog arrives next, for sorting dogs that are not here yet.
    func nextArrival(after date: Date, calendar: Calendar = .current) -> Date {
        nextVisit(after: date, calendar: calendar).map { arrival(on: $0, calendar: calendar) } ?? stayStart
    }

    /// Whether the stay has not begun yet. A weekly dog is upcoming between its visits.
    func isUpcoming(at date: Date, calendar: Calendar = .current) -> Bool {
        if isWeekly { return !isStaying(at: date, calendar: calendar) && nextVisit(after: date, calendar: calendar) != nil }
        return !isMine && date < calendar.startOfDay(for: stayStart)
    }

    /// Whether the stay is over, by date or ended by hand. Never true for your own dog.
    func hasEnded(at date: Date, calendar: Calendar = .current) -> Bool {
        !isMine && !isStaying(at: date, calendar: calendar) && !isUpcoming(at: date, calendar: calendar)
    }

    /// The dates of the stay, such as "1月3日 – 1月5日", or "每週一、三" for a weekly dog.
    var stayText: String {
        if isWeekly, let weekdays {
            return weekdays.count == 7 ? "每天" : "每週" + Self.weekOrder.filter(weekdays.contains).map(Self.weekdayName).joined(separator: "、")
        }
        let style = Date.FormatStyle.dateTime.month().day()
        let start = stayStart.formatted(style), end = stayEnd.formatted(style)
        return start == end ? start : "\(start) – \(end)"
    }

    /// Photos on this phone taken after this are offered for the next update. The first one looks back a day at most.
    func photosSince(now: Date = .now) -> Date {
        ownUpdate ?? max(stayStart, now.addingTimeInterval(-86_400))
    }

    /// Monday to Sunday.
    static let weekOrder = [2, 3, 4, 5, 6, 7, 1]
    static func weekdayName(_ weekday: Int) -> String { ["日", "一", "二", "三", "四", "五", "六"][(weekday + 6) % 7] }

    var nextUpdateDue: Date { nextUpdateDue(at: .now) }

    /// A weekly dog's timer starts over when it arrives, so the days it was away don't count.
    func nextUpdateDue(at now: Date, calendar: Calendar = .current) -> Date {
        var from = lastUpdate ?? stayStart
        if isWeekly {
            let day = isStaying(at: now, calendar: calendar) ? now : nextVisit(after: now, calendar: calendar)
            if let day { from = max(lastUpdate ?? .distantPast, arrival(on: day, calendar: calendar)) }
        }
        return from.addingTimeInterval(Double(updateIntervalHours) * 3600)
    }

    /// Times to remind you of an update. Reminders are only rescheduled while the app is open, so a weekly dog gets one for each of its next visits.
    func reminderTimes(now: Date, calendar: Calendar = .current) -> [Date] {
        guard isWeekly else {
            let due = nextUpdateDue(at: now, calendar: calendar)
            return due > now && isStaying(at: due, calendar: calendar) ? [due] : []
        }
        var times: [Date] = []
        var visit = isStaying(at: now, calendar: calendar) ? now : nextVisit(after: now, calendar: calendar)
        for _ in 0..<Self.remindedVisits {
            guard let day = visit else { break }
            let due = nextUpdateDue(at: day, calendar: calendar)
            // A reminder after the day is over would come when the dog has gone home.
            if due > now, calendar.isDate(due, inSameDayAs: day), isStaying(at: due, calendar: calendar) { times.append(due) }
            visit = nextVisit(after: day, calendar: calendar)
        }
        return times
    }

    /// iOS keeps at most 64 reminders for the whole app.
    static let remindedVisits = 7

    private func arrival(on day: Date, calendar: Calendar) -> Date {
        let time = calendar.dateComponents([.hour, .minute], from: stayStart)
        return calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: 0, of: day) ?? day
    }
}

enum CareKind: String, Codable, CaseIterable, Identifiable {
    case walk, meal, pee, poop, medicine, play, rest, note
    var id: String { rawValue }

    var title: String {
        switch self {
        case .walk: "散步"
        case .meal: "吃飯"
        case .pee: "尿尿"
        case .poop: "便便"
        case .medicine: "吃藥"
        case .play: "玩耍"
        case .rest: "休息"
        case .note: "備註"
        }
    }

    var symbol: String {
        switch self {
        case .walk: "figure.walk"
        case .meal: "fork.knife"
        case .pee: "drop.fill"
        case .poop: "leaf.fill"
        case .medicine: "pills.fill"
        case .play: "tennisball.fill"
        case .rest: "moon.zzz.fill"
        case .note: "square.and.pencil"
        }
    }
}

struct CareEvent: Identifiable, Codable, Hashable {
    var id = UUID()
    var dogID: UUID
    var kind: CareKind
    var date = Date.now
    var note = ""
}

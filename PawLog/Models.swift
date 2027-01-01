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
        if let endedAt, date >= endedAt { return false }
        return isPlanned(at: date, calendar: calendar)
    }

    /// Whether the stay would still be going on if you hadn't ended it by hand.
    func canResume(at date: Date, calendar: Calendar = .current) -> Bool {
        endedAt != nil && isPlanned(at: date, calendar: calendar)
    }

    private func isPlanned(at date: Date, calendar: Calendar) -> Bool {
        guard !isMine else { return false }
        let start = calendar.startOfDay(for: stayStart)
        let lastDay = calendar.startOfDay(for: stayEnd)
        guard let end = calendar.date(byAdding: .day, value: 1, to: lastDay) else { return false }
        return date >= start && date < end
    }

    /// Whether the stay has not begun yet.
    func isUpcoming(at date: Date, calendar: Calendar = .current) -> Bool {
        !isMine && date < calendar.startOfDay(for: stayStart)
    }

    /// The dates of the stay, such as "1月3日 – 1月5日".
    var stayText: String {
        let style = Date.FormatStyle.dateTime.month().day()
        let start = stayStart.formatted(style), end = stayEnd.formatted(style)
        return start == end ? start : "\(start) – \(end)"
    }

    /// Photos on this phone taken after this are offered for the next update. The first one looks back a day at most.
    func photosSince(now: Date = .now) -> Date {
        ownUpdate ?? max(stayStart, now.addingTimeInterval(-86_400))
    }

    var nextUpdateDue: Date {
        (lastUpdate ?? stayStart).addingTimeInterval(Double(updateIntervalHours) * 3600)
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

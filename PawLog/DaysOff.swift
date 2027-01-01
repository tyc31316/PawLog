import Foundation

/// A day you take no dogs. Kept as a date without a time, so it stays the same day on both phones and in any time zone.
struct DayOff: Hashable, Comparable, Codable {
    /// Such as "2027-01-05", which also sorts by date.
    let text: String

    init(_ date: Date, calendar: Calendar = .current) {
        let parts = Self.gregorian(calendar).dateComponents([.year, .month, .day], from: date)
        text = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Names come from the other phone, so anything that isn't a real day is refused.
    init?(text: String) {
        guard text.wholeMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2}/#) != nil else { return nil }
        self.text = text
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        guard let date = date(calendar: utc), DayOff(date, calendar: utc) == self else { return nil }
    }

    init(from decoder: Decoder) throws { text = try decoder.singleValueContainer().decode(String.self) }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }

    /// The start of the day.
    func date(calendar: Calendar = .current) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Self.gregorian(calendar).date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])).map(calendar.startOfDay)
    }

    static func < (a: DayOff, b: DayOff) -> Bool { a.text < b.text }

    /// All days from the first to the last date, both included.
    static func days(from first: Date, through last: Date, calendar: Calendar = .current) -> Set<DayOff> {
        var days: Set<DayOff> = [], day = calendar.startOfDay(for: first)
        while day <= last {
            days.insert(DayOff(day, calendar: calendar))
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return days
    }

    /// Lists days with runs joined, such as "1月5日 – 1月8日、1月10日".
    static func list(_ days: Set<DayOff>, calendar: Calendar = .current) -> String {
        var runs: [(first: Date, last: Date)] = []
        for day in days.sorted().compactMap({ $0.date(calendar: calendar) }) {
            if let last = runs.last?.last, calendar.date(byAdding: .day, value: 1, to: last) == day { runs[runs.count - 1].last = day }
            else { runs.append((day, day)) }
        }
        func name(_ date: Date) -> String {
            let parts = gregorian(calendar).dateComponents([.month, .day], from: date)
            return "\(parts.month ?? 0)月\(parts.day ?? 0)日"
        }
        return runs.map { $0.first == $0.last ? name($0.first) : "\(name($0.first)) – \(name($0.last))" }.joined(separator: "、")
    }

    /// The phone may use another calendar, such as the Buddhist one, which counts years differently.
    private static func gregorian(_ calendar: Calendar) -> Calendar {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian
    }
}

extension Dog {
    /// The given days on which the dog is here, or comes if it is a weekly dog.
    func days(among days: Set<DayOff>, calendar: Calendar = .current) -> Set<DayOff> {
        days.filter { $0.date(calendar: calendar).map { isOnCalendar($0, calendar: calendar) } == true }
    }

    /// Cancels a weekly dog's visits on the days you take no dogs. Single stays are left alone, because you decide about those yourself.
    mutating func cancelVisits(on daysOff: Set<DayOff>, calendar: Calendar = .current) {
        guard isWeekly else { return }
        for day in days(among: daysOff, calendar: calendar) {
            if let date = day.date(calendar: calendar) { setSkipped(true, on: date, calendar: calendar) }
        }
    }

    /// The given days on which a weekly dog would come if its visit weren't canceled.
    func canceledVisits(among days: Set<DayOff>, calendar: Calendar = .current) -> Set<DayOff> {
        guard isWeekly else { return [] }
        var usual = self
        usual.skippedDays = nil
        return usual.days(among: days, calendar: calendar).subtracting(self.days(among: days, calendar: calendar))
    }

    /// Whether this version has other dates than the old one, which replaces an end set by hand.
    func hasOtherDates(than old: Dog) -> Bool {
        stayStart != old.stayStart || stayEnd != old.stayEnd || weekdays != old.weekdays || weeklyEnd != old.weeklyEnd
    }

    /// Days of a single stay, from today on, to warn about before saving. Days the saved version already covered were accepted before.
    func newConflicts(with daysOff: Set<DayOff>, replacing old: Dog?, today: Date = .now, calendar: Calendar = .current) -> Set<DayOff> {
        guard !isWeekly else { return [] }
        var dog = self
        if let old, hasOtherDates(than: old) { dog.endedAt = nil }
        let first = DayOff(today, calendar: calendar)
        let coming = daysOff.filter { $0 >= first }
        // A weekly dog never came on these days, so changing it to a single stay warns about all of them.
        return dog.days(among: coming, calendar: calendar).subtracting(old?.days(among: coming, calendar: calendar) ?? [])
    }
}

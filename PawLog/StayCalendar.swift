import Foundation

extension Dog {
    /// The first and last day of the stay, as starts of days. A stay ended by hand still counts on the day it ended.
    func stayDays(calendar: Calendar = .current) -> ClosedRange<Date> {
        let first = calendar.startOfDay(for: stayStart)
        let last = calendar.startOfDay(for: min(stayEnd, endedAt ?? stayEnd))
        return first...max(first, last)
    }

    /// Whether the dog is drawn on that day, given as the start of the day.
    func isOnCalendar(_ day: Date, calendar: Calendar = .current) -> Bool {
        isWeekly ? comes(on: day, calendar: calendar) : !isMine && stayDays(calendar: calendar).contains(day)
    }
}

/// Lays out stays on a month grid.
enum StayCalendar {
    /// The part of a stay that falls within one week.
    struct Bar: Identifiable, Equatable {
        var dogID: UUID
        /// Day positions within the week, 0 to 6.
        var columns: ClosedRange<Int>
        /// The line the bar is drawn on, 0 at the top.
        var lane: Int
        /// Whether the stay really begins or ends here, rather than continuing in another week.
        var isStart: Bool
        var isEnd: Bool
        /// A weekly dog can have several bars in one week.
        var id: String { "\(dogID)-\(columns.lowerBound)" }
    }

    /// How many months after the current one can be shown.
    static let monthsAhead = 12

    /// The days that can be shown: from the start of this month to the last day of the month a year from now.
    static func range(today: Date, calendar: Calendar = .current) -> ClosedRange<Date> {
        let first = monthStart(of: today, calendar: calendar)
        let end = calendar.date(byAdding: DateComponents(month: monthsAhead + 1, day: -1), to: first) ?? first
        return first...max(first, end)
    }

    static func monthStart(of date: Date, calendar: Calendar = .current) -> Date {
        calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
    }

    /// The weeks that cover the month of the date, each with 7 days, including days of the neighboring months.
    static func weeks(of date: Date, calendar: Calendar = .current) -> [[Date]] {
        guard let month = calendar.dateInterval(of: .month, for: date),
              var day = calendar.dateInterval(of: .weekOfYear, for: month.start)?.start else { return [] }
        var weeks: [[Date]] = []
        while day < month.end {
            let week = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: day) }
            guard week.count == 7, let next = calendar.date(byAdding: .day, value: 7, to: day) else { break }
            weeks.append(week)
            day = next
        }
        return weeks
    }

    /// The dogs staying on the day, earliest arrival first.
    static func dogs(_ dogs: [Dog], on day: Date, calendar: Calendar = .current) -> [Dog] {
        let day = calendar.startOfDay(for: day)
        return sorted(dogs.filter { $0.isOnCalendar(day, calendar: calendar) }, calendar: calendar)
    }

    /// A bar for each run of days a dog is here during the week, or for each visit of a weekly dog, placed so that bars on the same lane never overlap.
    static func bars(_ dogs: [Dog], week: [Date], calendar: Calendar = .current) -> [Bar] {
        guard let first = week.first, let last = week.last,
              let before = calendar.date(byAdding: .day, value: -1, to: first),
              let after = calendar.date(byAdding: .day, value: 1, to: last) else { return [] }
        var bars: [(order: Int, bar: Bar)] = []
        for (order, dog) in sorted(dogs, calendar: calendar).enumerated() {
            let here = week.map { dog.isOnCalendar($0, calendar: calendar) }
            var column = 0
            while column < here.count {
                guard here[column] else { column += 1; continue }
                let start = column
                // A weekly dog goes home every day, so its days are never joined.
                repeat { column += 1 } while !dog.isWeekly && column < here.count && here[column]
                bars.append((order, Bar(dogID: dog.id, columns: start...(column - 1), lane: 0,
                                        isStart: dog.isWeekly || start > 0 || !dog.isOnCalendar(before, calendar: calendar),
                                        isEnd: dog.isWeekly || column < here.count || !dog.isOnCalendar(after, calendar: calendar))))
            }
        }
        var lastColumns: [Int] = []
        // Going from left to right fills gaps, so a week never needs more lanes than its busiest day has dogs.
        return bars.sorted { ($0.bar.columns.lowerBound, $0.order) < ($1.bar.columns.lowerBound, $1.order) }.map { _, bar in
            var bar = bar
            bar.lane = lastColumns.firstIndex { $0 < bar.columns.lowerBound } ?? lastColumns.count
            if bar.lane == lastColumns.count { lastColumns.append(bar.columns.upperBound) }
            else { lastColumns[bar.lane] = bar.columns.upperBound }
            return bar
        }
    }

    /// Leaves out your own dog, which has no stay.
    private static func sorted(_ dogs: [Dog], calendar: Calendar) -> [Dog] {
        dogs.filter { !$0.isMine }.map { ($0, $0.stayDays(calendar: calendar)) }
            .sorted { a, b in
                if a.1.lowerBound != b.1.lowerBound { return a.1.lowerBound < b.1.lowerBound }
                if a.1.upperBound != b.1.upperBound { return a.1.upperBound > b.1.upperBound }
                return a.0.id.uuidString < b.0.id.uuidString
            }
            .map(\.0)
    }
}

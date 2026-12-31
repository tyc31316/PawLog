import Foundation

extension Dog {
    /// The first and last day of the stay, as starts of days. A stay ended by hand still counts on the day it ended.
    func stayDays(calendar: Calendar = .current) -> ClosedRange<Date> {
        let first = calendar.startOfDay(for: stayStart)
        let last = calendar.startOfDay(for: min(stayEnd, endedAt ?? stayEnd))
        return first...max(first, last)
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
        var id: UUID { dogID }
        /// Whether the dog arrives or leaves during this week.
        var isChange: Bool { isStart || isEnd }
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
        return sorted(dogs.filter { $0.stayDays(calendar: calendar).contains(day) }, calendar: calendar)
    }

    /// One bar per dog staying during the week, placed so that bars on the same lane never overlap.
    /// Dogs arriving or leaving come first; dogs staying the whole week fill the lanes below them.
    static func bars(_ dogs: [Dog], week: [Date], calendar: Calendar = .current) -> [Bar] {
        guard let first = week.first, let last = week.last else { return [] }
        var lastColumns: [Int] = []
        let bars = sorted(dogs, calendar: calendar).compactMap { dog -> Bar? in
            let days = dog.stayDays(calendar: calendar)
            guard let start = week.firstIndex(where: days.contains), let end = week.lastIndex(where: days.contains) else { return nil }
            return Bar(dogID: dog.id, columns: start...end, lane: 0,
                       isStart: days.lowerBound >= first, isEnd: days.upperBound <= last)
        }
        return (bars.filter(\.isChange) + bars.filter { !$0.isChange }).map { bar in
            var bar = bar
            bar.lane = lastColumns.firstIndex { $0 < bar.columns.lowerBound } ?? lastColumns.count
            if bar.lane == lastColumns.count { lastColumns.append(bar.columns.upperBound) }
            else { lastColumns[bar.lane] = bar.columns.upperBound }
            return bar
        }
    }

    /// How many lanes to draw; dogs on the lanes below are counted as "+n" on one extra line.
    /// Aims for maxLines lines in total, but never hides a dog that arrives or leaves during the week.
    static func shownLanes(_ bars: [Bar], maxLines: Int) -> Int {
        let total = (bars.map(\.lane).max() ?? -1) + 1
        let needed = (bars.filter(\.isChange).map(\.lane).max() ?? -1) + 1
        let shown = max(needed, maxLines - 1)
        // A single remaining lane fits on the line "+n" would take.
        return total <= shown + 1 ? total : shown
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

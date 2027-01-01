import EventKit
import Foundation

/// A calendar event that can be turned into a dog.
struct CalendarStay: Identifiable, Hashable {
    /// Identifies the event, so one that was already imported can be recognized.
    var id: String
    var title: String
    var start: Date
    var end: Date
    var calendarID = ""
    var calendarName = ""

    /// The last moment of the event. An event ending at midnight must not add another day, because whole days count.
    var lastMoment: Date { max(start, end.addingTimeInterval(-1)) }

    /// The dog with the event's name and dates, as a single stay. Everything else is kept, and so is the name if the event has none or the dog was chosen from the archive.
    func filling(_ dog: Dog) -> Dog {
        var dog = dog
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, dog.archiveID == nil { dog.name = name }
        dog.isMine = false
        dog.weekdays = nil
        dog.weeklyEnd = nil
        dog.skippedDays = nil
        dog.stayStart = start
        dog.stayEnd = lastMoment
        dog.calendarEventID = id
        return dog
    }

    /// The first and last day of the event as far as they can be chosen; nil if none of it can.
    func days(within range: ClosedRange<Date>, calendar: Calendar = .current) -> ClosedRange<Date>? {
        let first = max(calendar.startOfDay(for: start), range.lowerBound)
        let last = min(calendar.startOfDay(for: lastMoment), range.upperBound)
        return first <= last ? first...last : nil
    }
}

/// Reads Apple Calendar. Never changes it.
@MainActor
final class CalendarReader {
    static let daysAhead = 180
    private let store = EKEventStore()

    func requestAccess() async -> Bool { (try? await store.requestFullAccessToEvents()) == true }

    /// Events in progress or starting within daysAhead days, earliest first.
    func stays(from now: Date = .now) -> [CalendarStay] {
        guard let end = Calendar.current.date(byAdding: .day, value: Self.daysAhead, to: now) else { return [] }
        let calendars = store.calendars(for: .event).filter { $0.type != .birthday }
        guard !calendars.isEmpty else { return [] }
        return store.events(matching: store.predicateForEvents(withStart: now, end: end, calendars: calendars))
            .compactMap { event in
                guard let id = event.eventIdentifier, let start = event.startDate, let end = event.endDate else { return nil }
                return CalendarStay(
                    // Every occurrence of a repeating event shares one identifier, so add the date to tell them apart.
                    id: event.hasRecurrenceRules ? "\(id)@\(Int(start.timeIntervalSince1970))" : id,
                    title: event.title ?? "", start: start, end: end,
                    calendarID: event.calendar?.calendarIdentifier ?? "", calendarName: event.calendar?.title ?? "")
            }
            .sorted { $0.start < $1.start }
    }
}

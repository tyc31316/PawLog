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

    /// The new dog, with only a name and dates; photos and notes are added later.
    func dog(named name: String) -> Dog {
        var dog = Dog()
        dog.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        dog.stayStart = start
        // The whole end day counts as part of the stay, so an event ending at midnight must not add another day.
        dog.stayEnd = max(start, end.addingTimeInterval(-1))
        dog.calendarEventID = id
        return dog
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

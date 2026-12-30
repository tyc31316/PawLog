import Foundation
import UserNotifications
var failed = 0
func check(_ ok: Bool, _ name: String) { print(ok ? "PASS" : "FAIL", name); if !ok { failed += 1 } }

let a = UUID(), b = UUID()
check(MatchRules.suggest([:]) == nil, "no suggestion without reference photos")
check(MatchRules.suggest([a: 0.4, b: 0.9]) == Suggestion(dogID: a, isClear: true), "a large gap is clear")
check(MatchRules.suggest([a: 0.85, b: 0.9]) == Suggestion(dogID: a, isClear: false), "a small gap needs confirmation")
check(MatchRules.suggest([a: 0.0001, b: 0.002])?.isClear == false, "nearly identical features are not clear")
check(MatchRules.suggest([a: 0.1])?.isClear == false, "a single candidate needs confirmation")

let t = Date(timeIntervalSince1970: 1_800_000_000)
func p(_ id: String, _ s: Double, _ q: Float, _ clear: Bool = true) -> RankedPhoto { .init(id: id, date: t + s, quality: q, isClear: clear) }
check(MatchRules.pick([p("x", 0, 0.2), p("y", 3, 0.8), p("z", 60, 0.1)]) == ["y", "z"], "only the best of a burst is kept")
check(MatchRules.pick([p("x", 0, 0.9, false), p("y", 60, 0.1)]) == ["y", "x"], "clear matches come first")
check(MatchRules.pick((0..<9).map { p("\($0)", Double($0) * 60, 0) }).count == 5, "at most five photos")
check(MatchRules.pick([p("x", 0, 0.9), p("y", 60, 0.1)], isDuplicate: { _, _ in true }) == ["x"], "only one of the duplicates is kept")

let sureA = Suggestion(dogID: a, isClear: true), maybeA = Suggestion(dogID: a, isClear: false), maybeB = Suggestion(dogID: b, isClear: false)
check(MatchRules.combine([]).isEmpty && MatchRules.combine([[], []]).isEmpty, "a video without matches has no suggestion")
check(MatchRules.combine([[sureA], [sureA], [maybeA], [maybeB]]) == [sureA], "a stray frame does not add another dog to a video")
check(MatchRules.combine([[sureA], [maybeA], [maybeA]]) == [maybeA], "one clear frame does not make a video clear")
check(Set(MatchRules.combine([[maybeA], [maybeA], [maybeA], [Suggestion(dogID: b, isClear: true)]]).map(\.dogID)) == [a, b], "a dog seen clearly but briefly is kept")
check(MatchRules.combine([[maybeA], [], [], []]) == [maybeA], "the most frequent dog is kept as a guess")
check(VideoTools.sampleTimes(duration: 12) == [1, 3, 5, 7, 9, 11] && VideoTools.sampleTimes(duration: 0).isEmpty && VideoTools.sampleTimes(duration: .nan).isEmpty, "frames are spread over the whole video")

var dog = Dog(); dog.name = "Momo"
var cal = Calendar(identifier: .gregorian); cal.timeZone = .gmt
dog.stayStart = cal.date(from: .init(year: 2027, month: 1, day: 1, hour: 15))!
dog.stayEnd = cal.date(from: .init(year: 2027, month: 1, day: 3))!
check(dog.isStaying(at: cal.date(from: .init(year: 2027, month: 1, day: 3, hour: 23))!, calendar: cal), "the whole end day counts")
check(!dog.isStaying(at: cal.date(from: .init(year: 2027, month: 1, day: 4))!, calendar: cal), "the day after does not count")

check(dog.isUpcoming(at: cal.date(from: .init(year: 2026, month: 12, day: 31, hour: 23))!, calendar: cal), "a future stay is upcoming")
check(!dog.isUpcoming(at: cal.date(from: .init(year: 2027, month: 1, day: 1))!, calendar: cal) && dog.isStaying(at: cal.date(from: .init(year: 2027, month: 1, day: 1))!, calendar: cal), "a stay is not upcoming from its first day")

func stay(_ start: DateComponents, _ end: DateComponents) -> Dog {
    CalendarStay(id: "event", title: "", start: cal.date(from: start)!, end: cal.date(from: end)!).dog(named: " Momo ")
}
let timed = stay(.init(year: 2027, month: 1, day: 1, hour: 15), .init(year: 2027, month: 1, day: 3, hour: 11))
check(timed.name == "Momo" && timed.calendarEventID == "event" && timed.referenceFiles.isEmpty, "an event becomes a dog with a trimmed name and no photos")
check(cal.component(.hour, from: timed.stayStart) == 15 && cal.component(.day, from: timed.stayEnd) == 3, "event times are kept")
check(cal.component(.day, from: stay(.init(year: 2027, month: 1, day: 1), .init(year: 2027, month: 1, day: 3)).stayEnd) == 2, "an event ending at midnight does not add a day")
let oldFile = Data(#"{"id":"\#(UUID())","name":"Old","breed":"","careNotes":"","stayStart":0,"stayEnd":0,"updateIntervalHours":6,"referenceFiles":[]}"#.utf8)
check((try? JSONDecoder().decode(Dog.self, from: oldFile))?.name == "Old", "data from before calendar import still loads")

let events = [CareEvent(dogID: dog.id, kind: .walk), CareEvent(dogID: dog.id, kind: .walk), CareEvent(dogID: a, kind: .medicine)]
let text = DraftWriter.draft(dog: dog, events: events, language: .english)
check(text.contains("Walks: 2") && !text.contains("Medication") && !text.contains("Meals"), "draft omits unlogged events and other dogs")

@MainActor func storeChecks() throws {
let folder = URL.temporaryDirectory.appendingPathComponent("pawlog-\(UUID())")
let store = Store(folder: folder)
store.save(dog); store.add(events[0])
let ref = try store.writeReference(Data([1]))
dog.referenceFiles = [ref]; store.save(dog)
store.finishUpdate(dogID: dog.id, assignments: ["photo": [dog.id]], at: t)
let again = Store(folder: folder)
check(again.dog(dog.id)?.lastUpdate == t && again.events(for: dog.id).count == 1 && again.confirmed["photo"] == [dog.id], "data survives reopening")
again.add(CareEvent(dogID: dog.id, kind: .meal, date: t + 60))
check(again.events(for: dog.id, since: again.dog(dog.id)?.lastUpdate).contains { $0.date == t + 60 }, "events logged while preparing an update are kept for next time")
again.setPending(.init(dogID: dog.id, assignments: ["new": [dog.id]], date: t + 120))
let reopened = Store(folder: folder)
check(reopened.pending == again.pending && reopened.dog(dog.id)?.lastUpdate == t, "an unconfirmed update survives reopening and is not recorded yet")
reopened.confirmPending()
check(reopened.pending == nil && reopened.dog(dog.id)?.lastUpdate == t + 120 && reopened.confirmed["new"] == [dog.id], "confirming records the update")
reopened.setPending(.init(dogID: dog.id, assignments: [:], date: t))
reopened.confirmPending()
check(reopened.dog(dog.id)?.lastUpdate == t + 120, "confirming an older update does not move the time back")
reopened.setPending(.init(dogID: dog.id, assignments: [:], date: t + 180))
reopened.discardPending()
check(Store(folder: folder).pending == nil && reopened.dog(dog.id)?.lastUpdate == t + 120, "discarding records nothing")
var fresh = Dog(); fresh.lastUpdate = nil
again.save(fresh); again.markUpdated(fresh.id)
check(again.dog(fresh.id)?.lastUpdate != nil && again.canUndoMark(fresh.id), "marking as updated can be undone")
check(!again.canUndoMark(fresh.id, now: .now + Store.undoWindow + 1), "undo ends after a few minutes")
again.undoMark(fresh.id)
check(again.dog(fresh.id)?.lastUpdate == nil && !again.canUndoMark(fresh.id), "undoing the first mark leaves no update time")
let before = Date.now - 3600
again.finishUpdate(dogID: fresh.id, assignments: [:], at: before)
again.markUpdated(fresh.id); again.undoMark(fresh.id)
check(again.dog(fresh.id)?.lastUpdate == before && Store(folder: folder).dog(fresh.id)?.lastUpdate == before, "undo restores and saves the previous update time")
again.markUpdated(fresh.id)
again.finishUpdate(dogID: fresh.id, assignments: [:], at: .now + 1)
check(!again.canUndoMark(fresh.id), "a newer update can't be undone by an old mark")
again.delete(again.dog(dog.id)!)
check(again.pending == nil, "deleting a dog drops its unconfirmed update")
check(again.confirmed.isEmpty && !FileManager.default.fileExists(atPath: again.referenceURL(ref).path), "deleting removes photos and assignments")
try Data("broken".utf8).write(to: folder.appendingPathComponent("data.json"))
let broken = Store(folder: folder); broken.save(dog)
check(broken.errorMessage != nil && (try! String(contentsOf: folder.appendingPathComponent("data.json"), encoding: .utf8)) == "broken", "a corrupt file is not overwritten")
try FileManager.default.removeItem(at: folder)
}
try storeChecks()

final class FakeCenter: ReminderCenter {
    var pending: [String] = [], asked = 0
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { asked += 1; return true }
    func removeAllPendingNotificationRequests() { pending = [] }
    func add(_ request: UNNotificationRequest) async throws { pending.append(request.identifier) }
}
let center = FakeCenter()
await Reminders.reschedule([], center: center)
check(center.asked == 0, "no permission request without dogs")
var staying = Dog(); staying.lastUpdate = .now
await Reminders.reschedule([staying], center: center)
check(center.pending == [staying.id.uuidString], "a staying dog gets a reminder")
await Reminders.reschedule([], center: center)
check(center.pending.isEmpty, "deleting the last dog clears reminders")
exit(failed == 0 ? 0 : 1)

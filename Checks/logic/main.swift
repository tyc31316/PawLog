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

var early = dog
let noon = cal.date(from: .init(year: 2027, month: 1, day: 2, hour: 12))!
early.endedAt = noon
check(early.isStaying(at: noon - 1, calendar: cal) && !early.isStaying(at: noon, calendar: cal) && !early.isUpcoming(at: noon, calendar: cal), "a stay ended by hand stops at that moment")
check(early.hasEnded(at: noon, calendar: cal) && !early.hasEnded(at: noon - 1, calendar: cal) && !dog.hasEnded(at: noon, calendar: cal) && dog.hasEnded(at: noon + 3 * 86_400, calendar: cal), "a stay has ended by hand or after its last day")
check(!dog.hasEnded(at: dog.stayStart - 86_400, calendar: cal), "an upcoming stay has not ended")
check(early.canResume(at: noon, calendar: cal) && !early.canResume(at: noon + 3 * 86_400, calendar: cal) && !dog.canResume(at: noon, calendar: cal), "only a stay ended early can be resumed")

func stay(_ start: DateComponents, _ end: DateComponents) -> Dog {
    CalendarStay(id: "event", title: " Momo ", start: cal.date(from: start)!, end: cal.date(from: end)!).filling(Dog())
}
let timed = stay(.init(year: 2027, month: 1, day: 1, hour: 15), .init(year: 2027, month: 1, day: 3, hour: 11))
check(timed.name == "Momo" && timed.calendarEventID == "event" && timed.referenceFiles.isEmpty, "an event becomes a dog with a trimmed name and no photos")
check(cal.component(.hour, from: timed.stayStart) == 15 && cal.component(.day, from: timed.stayEnd) == 3, "event times are kept")
check(cal.component(.day, from: stay(.init(year: 2027, month: 1, day: 1), .init(year: 2027, month: 1, day: 3)).stayEnd) == 2, "an event ending at midnight does not add a day")
var draft = Dog(); draft.name = "Typed"; draft.careNotes = "pills"; draft.weekdays = [2]
let untitled = CalendarStay(id: "event", title: " ", start: timed.stayStart, end: timed.stayEnd)
check(untitled.filling(draft).name == "Typed" && untitled.filling(draft).careNotes == "pills" && untitled.filling(draft).id == draft.id && !untitled.filling(draft).isWeekly, "choosing an event keeps what was already entered")
func january(_ day: Int) -> Date { cal.date(from: .init(year: 2027, month: 1, day: day))! }
check(untitled.days(within: january(2)...january(31), calendar: cal) == january(2)...january(3) && untitled.days(within: january(4)...january(31), calendar: cal) == nil, "an event in progress only fills in days from today on")
let oldFile = Data(#"{"id":"\#(UUID())","name":"Old","breed":"","careNotes":"","stayStart":0,"stayEnd":0,"updateIntervalHours":6,"referenceFiles":[]}"#.utf8)
check((try? JSONDecoder().decode(Dog.self, from: oldFile))?.name == "Old", "data from before calendar import still loads")

let events = [CareEvent(dogID: dog.id, kind: .walk), CareEvent(dogID: dog.id, kind: .walk), CareEvent(dogID: a, kind: .medicine)]
let text = DraftWriter.draft(dog: dog, events: events)
check(text.contains("Walks: 2") && !text.contains("Medication") && !text.contains("Meals"), "draft omits unlogged events and other dogs")
check(DraftWriter.draft(dog: dog, events: events, opening: "Hello!") == "Hello!\n\n• Walks: 2", "logged events follow the AI's text")
check(DraftWriter.draft(dog: dog, events: [], opening: "Hello!") == "Hello!", "the AI's text stands alone without events")
check(AIWriter.spread([1, 2, 3, 4, 5, 6], count: 3) == [2, 4, 6] && AIWriter.spread([1, 2], count: 3) == [1, 2], "items are spread evenly and keep their order")

var updated = Dog(), late = Dog(), over = Dog()
updated.ownUpdate = .now; late.ownUpdate = .now - 7200; late.lastUpdate = .now // The other phone's update doesn't count.
over.stayStart = .now - 10 * 86_400; over.stayEnd = .now - 5 * 86_400
let taken = Date.now - 3600
func cleanup(_ tags: Set<UUID>, dogs count: Int = 1, clear: Bool = true, confirmed: Bool = false, byHand: Bool = false) -> CleanupGroup {
    CleanupRules.group(.init(id: "photo", date: taken, dogCount: count, suggestions: tags.map { .init(dogID: $0, isClear: clear) },
                             tags: tags, isConfirmed: confirmed, isHandTagged: byHand), dogs: [updated, late, over], now: .now)
}
check(cleanup([updated.id]) == .ready, "a clear photo of an updated dog can be cleaned up")
check(cleanup([updated.id, late.id], dogs: 2) == .waiting([late.id]), "a photo waits until every dog in it is updated")
check(cleanup([over.id]) == .ready, "a dog whose stay is over is not waited for")
check(cleanup([updated.id], clear: false) == .unsure && cleanup([updated.id], clear: false, confirmed: true) == .ready, "an unclear match needs confirmation once")
check(cleanup([updated.id], dogs: 2, confirmed: true) == .unsure, "an untagged second dog needs confirmation")
check(cleanup([updated.id], dogs: 2, clear: false, byHand: true) == .ready, "tags set by hand on the screen are trusted")
check(cleanup([], byHand: true) == .unsure && cleanup([UUID()]) == .unsure, "a photo without a known dog is never ready")
check(!CleanupRules.isRelevant(date: taken, possible: [late.id], dogs: [updated, late], now: .now)
    && CleanupRules.isRelevant(date: taken, possible: [updated.id, late.id], dogs: [updated, late], now: .now), "photos nobody is done with are not examined")

var ola = Dog(); ola.isMine = true; ola.ownUpdate = .now
func ownCleanup(_ suggestions: [Suggestion], confirmed: Set<UUID>? = nil, dogs count: Int = 1) -> CleanupGroup {
    let dogs = [updated, late, ola]
    return CleanupRules.group(.init(id: "photo", date: taken, dogCount: count, suggestions: suggestions,
                                    tags: CleanupRules.tags(confirmed: confirmed, suggestions: suggestions, dogCount: count, dogs: dogs),
                                    isConfirmed: confirmed != nil), dogs: dogs, now: .now)
}
let sureOla = Suggestion(dogID: ola.id, isClear: true), maybeOla = Suggestion(dogID: ola.id, isClear: false)
let sureGuest = Suggestion(dogID: updated.id, isClear: true)
check(ola.mayAppear(at: .distantPast) && ola.mayAppear(at: .distantFuture) && !late.mayAppear(at: .distantPast), "your own dog may be in any photo")
check(!ola.isStaying(at: .now) && !ola.isUpcoming(at: .distantPast) && !ola.canResume(at: .now), "your own dog has no stay")
check((try? JSONDecoder().decode(Dog.self, from: JSONEncoder().encode(ola)))?.isMine == true
      && (try? JSONDecoder().decode(Dog.self, from: oldFile))?.isMine == false, "whose dog it is is saved, and dogs from older versions are guests")
check(ownCleanup([sureOla]) == .own && ownCleanup([maybeOla]) == .own && !CleanupGroup.own.canCollect, "photos of your own dog are kept, even if unclear")
check(ownCleanup([sureGuest, sureOla], dogs: 2) == .own, "a photo of your own dog with a guest is kept")
check(ownCleanup([sureGuest, sureOla], confirmed: [updated.id], dogs: 2) == .own, "your own dog is noticed in photos confirmed before it was added")
check(ownCleanup([sureOla], confirmed: [updated.id]) == .ready, "a wrong match with your own dog can be corrected")
check(!CleanupRules.isRelevant(date: taken, possible: [ola.id], dogs: [updated, ola], now: .now), "photos that can only show your own dog are not examined")

func cacheChecks() async throws {
let folder = URL.temporaryDirectory.appendingPathComponent("pawlog-cache-\(UUID())")
let cache = RecognitionCache(folder: folder)
let photo = "ABC-1/L0/001"
let findings = Findings(dogCount: 2, frames: [[Data(floats: [1, 0]), Data(floats: [0, 1])]], quality: 0.5, cover: Data([1]))
check(Data(floats: [0.1, -2, .pi]).floats == [0.1, -2, .pi], "features survive saving exactly")
check(cache.read(photo, signature: "a") == nil, "an unseen photo has no findings")
cache.write(findings, for: photo, signature: "a")
check(RecognitionCache(folder: folder).read(photo, signature: "a") == findings, "findings survive reopening")
check(cache.read(photo, signature: "b") == nil, "an edited photo is examined again")
check(cache.ids == [photo], "saved photos are listed by their original ID")

// Reference features are read from the cache too, so no image or model is needed here.
cache.write(Findings(dogCount: 1, frames: [[Data(floats: [1, 0])]]), for: "ref-a.jpg", signature: "")
cache.write(Findings(dogCount: 1, frames: [[Data(floats: [0, 1])]]), for: "ref-b.jpg", signature: "")
let matcher = PhotoMatcher(cache: cache)
let refA = folder.appendingPathComponent("ref-a.jpg"), refB = folder.appendingPathComponent("ref-b.jpg")
_ = try await matcher.loadReferences([a: [refA]])
let first = await matcher.identify(findings, candidates: [a, b])
_ = try await matcher.loadReferences([a: [refA], b: [refB]])
let both = await matcher.identify(findings, candidates: [a, b]), onlyB = await matcher.identify(findings, candidates: [b])
check(first.map(\.dogID) == [a], "saved findings match the dogs known at the time")
check(Set(both.map(\.dogID)) == [a, b] && both.allSatisfy(\.isClear), "a dog added later is recognized from saved findings")
check(onlyB.map(\.dogID) == [b], "only dogs staying at the time are suggested")

try Data("broken".utf8).write(to: folder.appendingPathComponent("ABC-1_L0_001"))
check(cache.read(photo, signature: "a") == nil, "a corrupt file only means examining the photo again")
cache.remove([photo])
check(!cache.ids.contains(photo), "removed photos are forgotten")
try FileManager.default.removeItem(at: folder)
}
try await cacheChecks()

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
let dataFile = folder.appendingPathComponent("data.json")
var old = try JSONSerialization.jsonObject(with: Data(contentsOf: dataFile)) as! [String: Any]
old["tracksOwnUpdates"] = nil
old["dogs"] = (old["dogs"] as! [[String: Any]]).map { $0.filter { $0.key != "ownUpdate" } }
let oldFolder = folder.appendingPathComponent("old")
try FileManager.default.createDirectory(at: oldFolder, withIntermediateDirectories: true)
try JSONSerialization.data(withJSONObject: old).write(to: oldFolder.appendingPathComponent("data.json"))
check(Store(folder: oldFolder).dog(dog.id)?.ownUpdate == t, "data from older versions continues from the last update")
again.setKept(["x", "y"], notKept: []); again.setKept([], notKept: ["y"]); again.setTags([a], on: "tagged")
let cleaned = Store(folder: folder)
check(cleaned.kept == ["x"] && cleaned.confirmed["tagged"] == [a], "photos left out of cleanup and tags set there are remembered")
again.setTags([dog.id], on: "tagged")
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
check(again.dog(fresh.id)?.ownUpdate == before, "undo restores this phone's own update time")
again.markUpdated(fresh.id)
again.finishUpdate(dogID: fresh.id, assignments: [:], at: .now + 1)
check(!again.canUndoMark(fresh.id), "a newer update can't be undone by an old mark")
again.endStay(fresh.id)
check(!again.dog(fresh.id)!.isStaying(at: .now) && !Store(folder: folder).dog(fresh.id)!.isStaying(at: .now), "ending a stay is saved")
var renamed = again.dog(fresh.id)!; renamed.name = "New"; again.save(renamed)
check(again.dog(fresh.id)?.endedAt != nil, "editing other details keeps the stay ended")
renamed.stayEnd += 86_400; again.save(renamed)
check(again.dog(fresh.id)?.endedAt == nil, "new dates replace an end set by hand")
again.endStay(fresh.id); again.resumeStay(fresh.id)
check(again.dog(fresh.id)!.isStaying(at: .now), "an ended stay can be resumed")
again.delete(again.dog(dog.id)!)
check(again.pending == nil, "deleting a dog drops its unconfirmed update")
check(again.confirmed.isEmpty && !FileManager.default.fileExists(atPath: again.referenceURL(ref).path), "deleting removes photos and assignments")
try Data("broken".utf8).write(to: folder.appendingPathComponent("data.json"))
let broken = Store(folder: folder); broken.save(dog)
check(broken.errorMessage != nil && (try! String(contentsOf: folder.appendingPathComponent("data.json"), encoding: .utf8)) == "broken", "a corrupt file is not overwritten")
try FileManager.default.removeItem(at: folder)
}
try storeChecks()

var gregorian = Calendar(identifier: .gregorian)
gregorian.timeZone = TimeZone(identifier: "Asia/Taipei")!
gregorian.firstWeekday = 1
func day(_ month: Int, _ day: Int, _ hour: Int = 0) -> Date { gregorian.date(from: DateComponents(year: 2027, month: month, day: day, hour: hour))! }
func stay(_ start: Date, _ end: Date, ended: Date? = nil) -> Dog {
    var dog = Dog(); dog.stayStart = start; dog.stayEnd = end; dog.endedAt = ended; return dog
}
let january = StayCalendar.weeks(of: day(1, 15), calendar: gregorian)
check(january.count == 6 && january.allSatisfy { $0.count == 7 } && january[0][0] == gregorian.date(byAdding: .day, value: -5, to: day(1, 1)) && january[5][0] == day(1, 31), "a month is covered by whole weeks")
let long = stay(day(1, 5, 15), day(1, 12, 9)), short = stay(day(1, 6), day(1, 7)), later = stay(day(1, 8), day(1, 9))
let endedEarly = stay(day(1, 5), day(1, 12), ended: day(1, 7, 10))
check(StayCalendar.dogs([long], on: day(1, 5), calendar: gregorian) == [long] && StayCalendar.dogs([long], on: day(1, 12, 20), calendar: gregorian) == [long]
      && StayCalendar.dogs([long], on: day(1, 13), calendar: gregorian).isEmpty, "arrival and departure days count in full")
check(StayCalendar.dogs([endedEarly], on: day(1, 7), calendar: gregorian) == [endedEarly] && StayCalendar.dogs([endedEarly], on: day(1, 8), calendar: gregorian).isEmpty, "an early end shortens the stay on the calendar")
let firstBars = StayCalendar.bars([later, short, long], week: january[1], calendar: gregorian)
check(firstBars == [.init(dogID: long.id, columns: 2...6, lane: 0, isStart: true, isEnd: false),
                    .init(dogID: short.id, columns: 3...4, lane: 1, isStart: true, isEnd: true),
                    .init(dogID: later.id, columns: 5...6, lane: 1, isStart: true, isEnd: true)], "overlapping stays get their own lane and free lanes are reused")
check(StayCalendar.bars([short, long], week: january[2], calendar: gregorian) == [.init(dogID: long.id, columns: 0...2, lane: 0, isStart: false, isEnd: true)], "a stay continues in the next week")

var resident = stay(day(1, 5), day(1, 12)); resident.isMine = true
check(StayCalendar.dogs([resident], on: day(1, 6), calendar: gregorian).isEmpty && StayCalendar.bars([resident], week: january[1], calendar: gregorian).isEmpty, "your own dog is not on the calendar")

let through = (0..<3).map { _ in stay(day(1, 1), day(1, 31)) }
let changing = (0..<5).map { _ in stay(day(1, 5), day(1, 12)) }
let busyWeek = StayCalendar.bars(through + changing, week: january[1], calendar: gregorian)
check(busyWeek.count == 8 && Set(busyWeek.map(\.lane)) == Set(0..<8), "every dog of a busy week gets its own lane")

let months = StayCalendar.range(today: day(1, 31), calendar: gregorian)
check(months.lowerBound == day(1, 1) && gregorian.dateComponents([.year, .month, .day], from: months.upperBound) == DateComponents(year: 2028, month: 1, day: 31), "the calendar goes from this month to the same month next year")

// 2027-01-04 is a Monday.
var weekly = stay(day(1, 4, 9), day(1, 4)); weekly.weekdays = [2, 4, 5]; weekly.updateIntervalHours = 6
func weeklyDays(_ dog: Dog, _ week: Int) -> [ClosedRange<Int>] { StayCalendar.bars([dog], week: january[week], calendar: gregorian).map(\.columns) }
check(weeklyDays(weekly, 0).isEmpty && weeklyDays(weekly, 1) == [1...1, 3...3, 4...4] && weeklyDays(weekly, 4) == [1...1, 3...3, 4...4], "a weekly dog has a bar for each day, from its first day on")
check(Set(StayCalendar.bars([weekly], week: january[1], calendar: gregorian).map(\.id)).count == 3, "bars of one dog have different IDs")
let yearAhead = gregorian.date(byAdding: .day, value: 364, to: day(1, 4))!
check(StayCalendar.dogs([weekly], on: yearAhead, calendar: gregorian) == [weekly], "a weekly dog is still marked a year later")
var everyDay = weekly; everyDay.weekdays = Set(1...7)
check(StayCalendar.bars([everyDay], week: january[2], calendar: gregorian) == (0...6).map { .init(dogID: everyDay.id, columns: $0...$0, lane: 0, isStart: true, isEnd: true) }, "a dog that comes every day still goes home each day")
let weekdayFill = stay(day(1, 5), day(1, 5))
check(StayCalendar.bars([weekly, weekdayFill], week: january[1], calendar: gregorian).allSatisfy { $0.lane == 0 }, "the days between visits are free for other dogs")
var stopping = weekly; stopping.weeklyEnd = day(1, 11, 9)
check(weeklyDays(stopping, 2) == [1...1] && !stopping.isUpcoming(at: day(1, 12), calendar: gregorian) && !stopping.isStaying(at: day(1, 13), calendar: gregorian), "a weekly dog stops after its last day")
check(weekly.isStaying(at: day(1, 6, 23), calendar: gregorian) && !weekly.isStaying(at: day(1, 5), calendar: gregorian) && weekly.isUpcoming(at: day(1, 5), calendar: gregorian)
      && weekly.isUpcoming(at: day(1, 1), calendar: gregorian) && !weekly.isUpcoming(at: day(1, 6), calendar: gregorian), "a weekly dog is staying on its days and upcoming between them")
var sentHome = weekly; sentHome.endedAt = day(1, 6, 15)
check(sentHome.isStaying(at: day(1, 6, 14), calendar: gregorian) && !sentHome.isStaying(at: day(1, 6, 16), calendar: gregorian) && sentHome.isStaying(at: day(1, 7), calendar: gregorian)
      && sentHome.canResume(at: day(1, 6, 16), calendar: gregorian) && !sentHome.canResume(at: day(1, 7), calendar: gregorian), "sending a weekly dog home only ends that day")
check(!sentHome.hasEnded(at: day(1, 6, 16), calendar: gregorian) && !weekly.hasEnded(at: day(1, 5), calendar: gregorian) && stopping.hasEnded(at: day(1, 12), calendar: gregorian), "a weekly dog has ended only after its last visit")
check(weekly.stayText == "每週一、三、四" && everyDay.stayText == "每天", "the weekly days are listed")
check(weekly.reminderTimes(now: day(1, 4, 10), calendar: gregorian).prefix(3) == [day(1, 4, 15), day(1, 6, 15), day(1, 7, 15)]
      && weekly.reminderTimes(now: day(1, 4, 10), calendar: gregorian).count == Dog.remindedVisits, "a weekly dog gets a reminder for each of its next visits")
var lately = weekly; lately.lastUpdate = day(1, 4, 12)
check(lately.nextUpdateDue(at: day(1, 4, 13), calendar: gregorian) == day(1, 4, 18) && lately.nextUpdateDue(at: day(1, 6, 10), calendar: gregorian) == day(1, 6, 15), "the days between visits don't make an update overdue")
lately.lastUpdate = day(1, 6, 20)
check(lately.reminderTimes(now: day(1, 6, 21), calendar: gregorian).first == day(1, 7, 15), "no reminder at night after a visit")
check(weekly.hasLeft(since: day(1, 4, 12), now: day(1, 6, 10), calendar: gregorian) && weekly.hasLeft(since: day(1, 6, 12), now: day(1, 7, 10), calendar: gregorian)
      && !weekly.hasLeft(since: day(1, 7, 8), now: day(1, 7, 10), calendar: gregorian)
      && weekly.hasLeft(since: day(1, 7, 12), now: day(1, 8), calendar: gregorian), "photos wait for an update until the day of the weekly visit is over")
var afternoon = weekly; afternoon.stayStart = day(1, 4, 14)
check(afternoon.reminderTimes(now: day(1, 4, 8), calendar: gregorian) == weekly.reminderTimes(now: day(1, 4, 8), calendar: gregorian) && afternoon.isStaying(at: day(1, 4, 8), calendar: gregorian), "an arrival time saved by an older version is ignored")

// Comes on Wednesdays; the one on January 13 is canceled.
var wednesdays = stay(day(1, 6), day(1, 6)); wednesdays.weekdays = [4]; wednesdays.setSkipped(true, on: day(1, 13, 15), calendar: gregorian)
check(!wednesdays.isStaying(at: day(1, 13, 10), calendar: gregorian) && !wednesdays.isOnCalendar(day(1, 13), calendar: gregorian) && wednesdays.nextVisit(after: day(1, 6), calendar: gregorian) == day(1, 20)
      && !wednesdays.hasEnded(at: day(1, 13), calendar: gregorian), "a canceled day is left out and the next visit is the one after it")
check(wednesdays.reminderTimes(now: day(1, 6, 10), calendar: gregorian).prefix(2) == [day(1, 6, 15), day(1, 20, 15)], "no reminder on a canceled day")
check(!wednesdays.isListedAsUpcoming(at: day(1, 7), calendar: gregorian) && !wednesdays.isListedAsUpcoming(at: day(1, 12, 23), calendar: gregorian) && wednesdays.isListedAsUpcoming(at: day(1, 13), calendar: gregorian)
      && !wednesdays.isListedAsUpcoming(at: day(1, 20), calendar: gregorian), "a weekly dog is listed as upcoming only within 7 days of its visit")
var wentHome = wednesdays; wentHome.endedAt = day(1, 6, 15)
check(wentHome.isListedAsUpcoming(at: day(1, 6, 16), calendar: gregorian) && !wentHome.isListedAsUpcoming(at: day(1, 7), calendar: gregorian), "a weekly dog sent home can be resumed that day even if it comes again much later")
check(weekly.upcomingText(at: day(1, 5), calendar: gregorian) == "1月6日（三）、1月7日（四）、1月11日（一）" && wednesdays.upcomingText(at: day(1, 13), calendar: gregorian) == "1月20日（三）", "an upcoming weekly dog shows the dates it comes within 7 days")
check(wentHome.upcomingText(at: day(1, 6, 16), calendar: gregorian) == "1月20日（三）", "a dog sent home shows its next date even if it is later")
check(stay(day(3, 1), day(3, 2)).isListedAsUpcoming(at: day(1, 1), calendar: gregorian), "a single stay is listed as upcoming however far away it is")
check(wednesdays.usualVisits(from: day(1, 6, 12), months: 1, calendar: gregorian) == [day(1, 6), day(1, 13), day(1, 20), day(1, 27), day(2, 3)], "canceled days are still offered for editing")
var manySkipped = wednesdays; for d in [6, 13, 20, 27] { manySkipped.setSkipped(true, on: day(1, d), calendar: gregorian) }
check(manySkipped.nextVisit(after: day(1, 1), calendar: gregorian) == day(2, 3), "several canceled days in a row are skipped")
manySkipped.weeklyEnd = day(1, 27)
check(manySkipped.hasEnded(at: day(1, 5), calendar: gregorian), "a weekly dog has ended if all remaining days are canceled")
check((try? JSONDecoder().decode(Dog.self, from: JSONEncoder().encode(wednesdays))) == wednesdays, "canceled days are saved")
wednesdays.setSkipped(false, on: day(1, 13), calendar: gregorian)
check(wednesdays.skippedDays == nil && wednesdays.comes(on: day(1, 13), calendar: gregorian), "a canceled day can be restored")
check((try? JSONDecoder().decode(Dog.self, from: JSONEncoder().encode(stopping))) == stopping && (try? JSONDecoder().decode(Dog.self, from: oldFile))?.isWeekly == false, "weekly days are saved, and dogs from older versions have none")

final class FakeCenter: ReminderCenter {
    var pending: [String] = [], asked = 0
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { asked += 1; return true }
    func removeAllPendingNotificationRequests() { pending = [] }
    func add(_ request: UNNotificationRequest) async throws { pending.append(request.identifier) }
}
let center = FakeCenter()
await Reminders.reschedule([], center: center)
check(center.asked == 0, "no permission request without dogs")
await Reminders.reschedule([ola], center: center)
check(center.asked == 0 && center.pending.isEmpty, "your own dog gets no reminder")
var staying = Dog(); staying.lastUpdate = .now
await Reminders.reschedule([staying], center: center)
check(center.pending == [staying.id.uuidString], "a staying dog gets a reminder")
var goneHome = staying; goneHome.endedAt = .now
await Reminders.reschedule([goneHome], center: center)
check(center.pending.isEmpty, "a stay ended by hand gets no reminder")
await Reminders.reschedule([], center: center)
check(center.pending.isEmpty, "deleting the last dog clears reminders")
// Days on which you take no dogs.
func off(_ days: Int...) -> Set<DayOff> { Set(days.map { DayOff(day(1, $0), calendar: gregorian) }) }
check(DayOff(day(1, 5, 23), calendar: gregorian).text == "2027-01-05" && DayOff(text: "2027-01-05")?.date(calendar: gregorian) == day(1, 5)
      && ["2027-02-30", "2027-1-5", "../../data", "2027-01-05x"].allSatisfy { DayOff(text: $0) == nil }, "days off are named by date, and other names are refused")
var buddhist = Calendar(identifier: .buddhist); buddhist.timeZone = gregorian.timeZone
check(DayOff(day(1, 5), calendar: buddhist).text == "2027-01-05" && DayOff(text: "2027-01-05")?.date(calendar: buddhist) == day(1, 5), "a phone with another calendar names the same day")
check(DayOff.days(from: day(1, 5, 9), through: day(1, 7), calendar: gregorian) == off(5, 6, 7), "a range of days off includes both ends")
check(DayOff.list(off(5, 6, 7, 10), calendar: gregorian) == "1月5日 – 1月7日、1月10日", "days in a row are listed together")
let guest = stay(day(1, 5, 15), day(1, 8))
check(guest.newConflicts(with: off(4, 8, 9), replacing: nil, today: day(1, 1), calendar: gregorian) == off(8), "a new stay warns about the days off it covers")
check(guest.newConflicts(with: off(5, 8), replacing: nil, today: day(1, 6), calendar: gregorian) == off(8), "days off in the past don't matter")
var longer = guest; longer.stayEnd = day(1, 9); longer.careNotes = "x"
check(guest.newConflicts(with: off(8, 9), replacing: guest, today: day(1, 1), calendar: gregorian).isEmpty
      && longer.newConflicts(with: off(8, 9), replacing: guest, today: day(1, 1), calendar: gregorian) == off(9), "an edit only warns about days it adds")
var endedGuest = guest; endedGuest.endedAt = day(1, 6, 12); var extended = endedGuest; extended.stayEnd = day(1, 9)
check(extended.newConflicts(with: off(9), replacing: endedGuest, today: day(1, 6), calendar: gregorian) == off(9), "new dates of a stay ended early are compared in full")
var canceled = weekly; canceled.cancelVisits(on: off(5, 6, 11), calendar: gregorian)
check(!canceled.comes(on: day(1, 6), calendar: gregorian) && !canceled.comes(on: day(1, 11), calendar: gregorian) && canceled.comes(on: day(1, 7), calendar: gregorian)
      && canceled.skippedDays?.count == 2 && weekly.newConflicts(with: off(6), replacing: nil, today: day(1, 1), calendar: gregorian).isEmpty, "a weekly dog's visits on days off are canceled without a warning")
check(canceled.canceledVisits(among: off(5, 6, 7), calendar: gregorian) == off(6), "only canceled visits can be restored")
var unchanged = guest; unchanged.cancelVisits(on: off(6), calendar: gregorian)
var ownDog = guest; ownDog.isMine = true
check(unchanged == guest && ownDog.newConflicts(with: off(6), replacing: nil, today: day(1, 1), calendar: gregorian).isEmpty, "single stays are never changed, and your own dog doesn't conflict")
// The archive of guests.
func dates(_ dog: Dog, _ now: Date) -> [Int] { dog.visits(at: now, calendar: gregorian).map { gregorian.component(.day, from: $0.first) } }
func states(_ dog: Dog, _ now: Date) -> [Visit.State] { dog.visits(at: now, calendar: gregorian).map(\.state) }
check(states(guest, day(1, 1)) == [.upcoming] && states(guest, day(1, 6)) == [.current] && states(guest, day(1, 9)) == [.past] && ownDog.visits(at: day(1, 6)).isEmpty, "a stay is one visit, and your own dog has none")
check(dates(weekly, day(1, 7, 12)) == [11, 7, 6, 4] && states(weekly, day(1, 7, 12)) == [.upcoming, .current, .past, .past], "a weekly dog has a visit for each day it came")
check(!dates(canceled, day(1, 10)).contains(6), "canceled days are not visits")
var back = guest; back.stayStart = day(1, 20); back.stayEnd = day(1, 22); back.keepVisits(of: guest, now: day(1, 15), calendar: gregorian)
check(dates(back, day(1, 15)) == [20, 5] && back.pastStays == [PastStay(first: DayOff(text: "2027-01-05")!, last: DayOff(text: "2027-01-08")!)], "moving a finished stay to later dates keeps the earlier visit")
var corrected = guest; corrected.stayEnd = day(1, 9); corrected.keepVisits(of: guest, now: day(1, 15), calendar: gregorian)
var moved = guest; moved.stayStart = day(1, 20); moved.stayEnd = day(1, 22); moved.keepVisits(of: guest, now: day(1, 2), calendar: gregorian)
check(corrected.pastStays == nil && moved.pastStays == nil, "corrected dates and a postponed stay leave no extra visit")
let before = dates(weekly, day(1, 15)).filter { $0 < 15 }
var changed = weekly; changed.weekdays = [1]; changed.keepVisits(of: weekly, now: day(1, 15), calendar: gregorian)
check(!before.isEmpty && dates(changed, day(1, 15)).filter { $0 < 15 } == before, "changing the weekdays doesn't change when the dog came before")
var stopped = weekly; stopped.weeklyEnd = day(1, 8); var resumed = stopped; resumed.weeklyEnd = nil; resumed.keepVisits(of: stopped, now: day(1, 20), calendar: gregorian)
check(dates(resumed, day(1, 20)).filter { $0 < 20 } == dates(stopped, day(1, 20)), "a weekly dog that comes again didn't come in between")
var again = Dog(); again.stayStart = day(2, 1); again.stayEnd = day(2, 3)
var saved = guest; saved.name = "Momo"; saved.updateIntervalHours = 4; saved.careNotes = "pills"; saved.referenceFiles = ["ref"]
again = ArchivedDog.all([saved, ownDog], now: day(1, 15), calendar: gregorian)[0].filling(again, photos: ["copy"])
check(again.name == "Momo" && again.updateIntervalHours == 4 && again.careNotes == "pills" && again.referenceFiles == ["copy"] && again.stayStart == day(2, 1) && again.id != saved.id, "a dog from the archive fills in everything but the dates")
let other = { var dog = Dog(); dog.name = "momo "; dog.stayStart = day(1, 2); dog.stayEnd = day(1, 2); return dog }()
let archive = ArchivedDog.all([other, saved, ownDog, again], now: day(1, 15), calendar: gregorian)
check(archive.map(\.id) == [saved.id, other.id] && archive[0].visits.count == 2 && archive[0].visitCount == 1 && archive[0].hasSameName(as: archive[1]), "stays of one dog are one entry, and dogs that only share a name are not merged")
again.referenceFiles = []
check(ArchivedDog.all([saved, again], now: day(1, 15), calendar: gregorian)[0].profile.referenceFiles == ["ref"], "an entry uses the latest photos there are")
check(Dog.onePerEntry([saved, other, again], at: day(1, 6), calendar: gregorian).map(\.id) == [saved.id, other.id] && Dog.onePerEntry([saved, again], at: day(1, 6), calendar: gregorian) { $0.id == again.id ? 1 : 0 }.map(\.id) == [again.id], "a dog with several stays is compared and listed once")
check(untitled.filling(again).name == "Momo" && CalendarStay(id: "e", title: "Boarding", start: day(3, 1), end: day(3, 2)).filling(again).name == "Momo", "choosing an event keeps the name of a dog from the archive")
// Correcting the dates of a visit.
func visit(_ dog: Dog, _ now: Date, on first: Int) -> Visit { dog.visits(at: now, calendar: gregorian).first { gregorian.component(.day, from: $0.first) == first }! }
var fixed = guest; fixed.changeDates(of: visit(guest, day(1, 15), on: 5), from: day(1, 10), through: day(1, 12), calendar: gregorian)
check(dates(fixed, day(1, 15)) == [10] && fixed.stayEnd == day(1, 12) && fixed.pastStays == nil, "correcting a visit doesn't keep the old dates")
var sent = guest; sent.endedAt = day(1, 6, 12); var sentEarlier = sent
sentEarlier.changeDates(of: visit(sent, day(1, 6, 13), on: 5), from: day(1, 4), through: day(1, 6), calendar: gregorian)
check(sentEarlier.endedAt == sent.endedAt && !sentEarlier.isStaying(at: day(1, 6, 13), calendar: gregorian) && dates(sentEarlier, day(1, 7)) == [4], "a new first day doesn't resume a stay ended by hand")
var shifted = weekly; shifted.changeDates(of: visit(weekly, day(1, 10), on: 6), from: day(1, 5), through: day(1, 5), calendar: gregorian)
check(dates(shifted, day(1, 10)).filter { $0 < 10 } == [7, 5, 4] && shifted.weekdays == weekly.weekdays, "one day of a weekly dog can be corrected")
shifted.changeDates(of: visit(shifted, day(1, 10), on: 5), from: day(1, 8), through: day(1, 9), calendar: gregorian)
check(dates(shifted, day(1, 10)).filter { $0 < 10 } == [8, 7, 4] && shifted.pastStays?.count == 1, "a kept visit can be corrected")
exit(failed == 0 ? 0 : 1)

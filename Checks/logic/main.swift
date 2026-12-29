import Foundation
import UserNotifications
var failed = 0
func check(_ ok: Bool, _ name: String) { print(ok ? "PASS" : "FAIL", name); if !ok { failed += 1 } }

let a = UUID(), b = UUID()
check(MatchRules.suggest([:]) == nil, "沒有參考照就不建議")
check(MatchRules.suggest([a: 0.4, b: 0.9]) == Suggestion(dogID: a, isClear: true), "差距大是明確")
check(MatchRules.suggest([a: 0.85, b: 0.9]) == Suggestion(dogID: a, isClear: false), "差距小要確認")
check(MatchRules.suggest([a: 0.0001, b: 0.002])?.isClear == false, "特徵幾乎相同時不能算明確")
check(MatchRules.suggest([a: 0.1])?.isClear == false, "只有一隻可比時要確認")

let t = Date(timeIntervalSince1970: 1_800_000_000)
func p(_ id: String, _ s: Double, _ q: Float, _ clear: Bool = true) -> RankedPhoto { .init(id: id, date: t + s, quality: q, isClear: clear) }
check(MatchRules.pick([p("x", 0, 0.2), p("y", 3, 0.8), p("z", 60, 0.1)]) == ["y", "z"], "連拍只留最好的")
check(MatchRules.pick([p("x", 0, 0.9, false), p("y", 60, 0.1)]) == ["y", "x"], "明確的優先")
check(MatchRules.pick((0..<9).map { p("\($0)", Double($0) * 60, 0) }).count == 5, "最多五張")
check(MatchRules.pick([p("x", 0, 0.9), p("y", 60, 0.1)], isDuplicate: { _, _ in true }) == ["x"], "重複畫面只留一張")

var dog = Dog(); dog.name = "Momo"
var cal = Calendar(identifier: .gregorian); cal.timeZone = .gmt
dog.stayStart = cal.date(from: .init(year: 2027, month: 1, day: 1, hour: 15))!
dog.stayEnd = cal.date(from: .init(year: 2027, month: 1, day: 3))!
check(dog.isStaying(at: cal.date(from: .init(year: 2027, month: 1, day: 3, hour: 23))!, calendar: cal), "結束日整天都算")
check(!dog.isStaying(at: cal.date(from: .init(year: 2027, month: 1, day: 4))!, calendar: cal), "隔天就不算")

let events = [CareEvent(dogID: dog.id, kind: .walk), CareEvent(dogID: dog.id, kind: .walk), CareEvent(dogID: a, kind: .medicine)]
let text = DraftWriter.draft(dog: dog, events: events, language: .english)
check(text.contains("Walks: 2") && !text.contains("Medication") && !text.contains("Meals"), "草稿不含未記錄或別隻狗的事")

@MainActor func storeChecks() throws {
let folder = URL.temporaryDirectory.appendingPathComponent("pawlog-\(UUID())")
let store = Store(folder: folder)
store.save(dog); store.add(events[0])
let ref = try store.writeReference(Data([1]))
dog.referenceFiles = [ref]; store.save(dog)
store.finishUpdate(dogID: dog.id, assignments: ["photo": [dog.id]], at: t)
let again = Store(folder: folder)
check(again.dog(dog.id)?.lastUpdate == t && again.events(for: dog.id).count == 1 && again.confirmed["photo"] == [dog.id], "重開後資料還在")
again.add(CareEvent(dogID: dog.id, kind: .meal, date: t + 60))
check(again.events(for: dog.id, since: again.dog(dog.id)?.lastUpdate).contains { $0.date == t + 60 }, "準備更新期間的新紀錄留到下次")
again.delete(again.dog(dog.id)!)
check(again.confirmed.isEmpty && !FileManager.default.fileExists(atPath: again.referenceURL(ref).path), "刪除會清掉照片與歸屬")
try Data("broken".utf8).write(to: folder.appendingPathComponent("data.json"))
let broken = Store(folder: folder); broken.save(dog)
check(broken.errorMessage != nil && (try! String(contentsOf: folder.appendingPathComponent("data.json"), encoding: .utf8)) == "broken", "壞檔不會被蓋掉")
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
check(center.asked == 0, "沒有狗時不詢問通知權限")
var staying = Dog(); staying.lastUpdate = .now
await Reminders.reschedule([staying], center: center)
check(center.pending == [staying.id.uuidString], "寄養中的狗會排提醒")
await Reminders.reschedule([], center: center)
check(center.pending.isEmpty, "刪掉最後一隻狗會清掉提醒")
exit(failed == 0 ? 0 : 1)

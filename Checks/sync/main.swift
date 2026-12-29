import CloudKit
import Foundation
// 用假的 iCloud 測試兩台手機的合併規則；不需要網路或帳號，也不會測到真正的 CloudKit 連線。
var failed = 0
func check(_ ok: Bool, _ name: String) { print(ok ? "PASS" : "FAIL", name); if !ok { failed += 1 } }

/// 和 CloudKit 一樣：版本對不上就拒絕，刪掉的紀錄不能再更新。
@MainActor final class FakeCloud {
    struct Entry { var record: CKRecord?; var version: Int }
    var entries: [String: Entry] = [:]
    var version = 0
}

@MainActor final class Phone {
    let store: Store, cloud: FakeCloud
    var seen: [String: Int] = [:], fetched = 0
    init(_ folder: URL, _ cloud: FakeCloud) {
        store = Store(folder: folder); self.cloud = cloud
    }

    func fetch(reversed: Bool = false) {
        let new = cloud.entries.filter { $0.value.version > fetched }.sorted { ($0.value.version < $1.value.version) != reversed }
        for (name, entry) in new {
            seen[name] = entry.version
            if let record = entry.record { store.receive([record]) } else { store.receiveDeletions([name]) }
        }
        fetched = cloud.version
    }

    func send() {
        for (name, change) in store.cloud!.dirty {
            let entry = cloud.entries[name]
            if change.deleted {
                cloud.version += 1
                cloud.entries[name] = .init(record: nil, version: cloud.version)
                store.receiveDeletions([name])
            } else if let record = store.record(for: name) {
                if let entry, entry.record == nil, seen[name] != nil { store.receiveDeletions([name]) }
                else if let entry, let server = entry.record, entry.version != seen[name] {
                    seen[name] = entry.version
                    store.receive([server])
                } else {
                    cloud.version += 1
                    cloud.entries[name] = .init(record: record, version: cloud.version)
                    seen[name] = cloud.version
                    store.didSave([record])
                }
            } else { store.dropMissing(name) }
        }
    }
    func sync() { fetch(); send(); send() }
}

@MainActor func run() throws {
    let base = URL.temporaryDirectory.appendingPathComponent("pawlog-sync-\(UUID())")
    defer { try? FileManager.default.removeItem(at: base) }
    let cloud = FakeCloud()
    let a = Phone(base.appendingPathComponent("a"), cloud), b = Phone(base.appendingPathComponent("b"), cloud)

    var momo = Dog(); momo.name = "Momo"
    let ref = try a.store.writeReference(Data([1, 2, 3])); momo.referenceFiles = [ref]
    a.store.save(momo); a.store.add(CareEvent(dogID: momo.id, kind: .walk))
    let t = Date(timeIntervalSinceReferenceDate: 820_000_000.125)
    a.store.finishUpdate(dogID: momo.id, assignments: ["local": [momo.id]], at: t)
    check(a.store.cloud == nil, "沒開啟同步時不記錄變更")
    var kuro = Dog(); kuro.name = "Kuro"; b.store.save(kuro)

    a.store.startCloud(zoneOwner: nil); a.sync()
    b.store.startCloud(zoneOwner: "owner"); b.fetch(reversed: true); b.sync(); a.sync()
    check(Set(a.store.dogs.map(\.name)) == ["Momo", "Kuro"] && Set(b.store.dogs.map(\.name)) == ["Momo", "Kuro"], "加入前的資料會合併")
    check(b.store.events(for: momo.id).count == 1 && b.store.dog(momo.id)?.lastUpdate == t, "順序顛倒也能收到紀錄和更新時間")
    check((try? Data(contentsOf: b.store.referenceURL(ref))) == Data([1, 2, 3]), "參考照片同步")
    check(b.store.confirmed.isEmpty, "照片歸屬只留在本機")
    check(b.store.record(for: "x") == nil && SyncName("ref-../../data.json") == nil, "不接受奇怪的名稱")

    let stale = b.store.dog(momo.id)!, t2 = t + 60
    a.store.finishUpdate(dogID: momo.id, assignments: [:], at: t2); a.sync()
    var edited = stale; edited.careNotes = "一天兩餐"; b.store.save(edited); b.sync(); a.sync()
    check(a.store.dog(momo.id)?.careNotes == "一天兩餐" && a.store.dog(momo.id)?.lastUpdate == t2 && b.store.dog(momo.id)?.lastUpdate == t2, "編輯不會蓋掉更新時間")

    // 兩邊離線各自修改：後改的為準，不管誰先上傳。
    edited.careNotes = "先改"; a.store.save(edited)
    Thread.sleep(forTimeInterval: 0.01)
    edited.careNotes = "後改"; b.store.save(edited)
    b.sync(); a.sync(); b.sync()
    check(a.store.dog(momo.id)?.careNotes == "後改" && b.store.dog(momo.id)?.careNotes == "後改", "後改的為準（後改先傳）")
    edited.careNotes = "先改"; a.store.save(edited)
    Thread.sleep(forTimeInterval: 0.01)
    edited.careNotes = "最後"; b.store.save(edited)
    a.sync(); b.send(); b.send(); a.sync()
    check(a.store.dog(momo.id)?.careNotes == "最後" && b.store.dog(momo.id)?.careNotes == "最後", "後改的為準（先改先傳）")

    // 上傳途中又改了一次，不能漏掉。
    edited.careNotes = "途中一"; a.store.save(edited)
    let inFlight = a.store.record(for: "dog-\(momo.id)")!
    edited.careNotes = "途中二"; a.store.save(edited)
    a.store.didSave([inFlight])
    check(a.store.cloud?.dirty["dog-\(momo.id)"] != nil, "上傳途中的修改會留著")
    a.sync(); b.sync()

    a.store.add(CareEvent(dogID: momo.id, kind: .pee)); b.store.add(CareEvent(dogID: momo.id, kind: .meal))
    a.sync(); b.sync(); a.sync()
    check(a.store.events(for: momo.id).count == 3 && b.store.events(for: momo.id).count == 3, "兩邊同時新增都保留")
    a.store.delete(a.store.events(for: momo.id).first { $0.kind == .walk }!); a.sync(); b.sync()
    check(!b.store.events(for: momo.id).contains { $0.kind == .walk }, "刪除紀錄會同步")

    a.store.add(CareEvent(dogID: momo.id, kind: .play))
    let reopened = Store(folder: base.appendingPathComponent("a"))
    check(reopened.cloud?.dirty.count == 1 && reopened.cloud?.systemFields.isEmpty == false, "重開後待上傳的變更還在")
    a.sync(); b.sync()

    edited.careNotes = "還在編輯"; b.store.save(edited)
    a.store.delete(a.store.dog(momo.id)!); a.sync(); b.sync(); a.sync()
    check(a.store.dog(momo.id) == nil && b.store.dog(momo.id) == nil && b.store.events(for: momo.id).isEmpty, "刪除優先，不會復活")
    check(!FileManager.default.fileExists(atPath: b.store.referenceURL(ref).path), "刪除會清掉另一台的照片")
    check(a.store.cloud!.dirty.isEmpty && b.store.cloud!.dirty.isEmpty, "沒有卡住的變更")
    b.store.stopCloud()
    check(b.store.dogs.map(\.name) == ["Kuro"] && b.store.cloud == nil, "停止同步後資料保留")
}
do { try MainActor.assumeIsolated { try run() } } catch { print("FAIL", error); failed += 1 }
exit(failed == 0 ? 0 : 1)

import CloudKit
import Foundation
// Tests the merge rules between two phones with a fake iCloud; needs no network or account, and does not cover real CloudKit connections.
var failed = 0
func check(_ ok: Bool, _ name: String) { print(ok ? "PASS" : "FAIL", name); if !ok { failed += 1 } }

/// Like CloudKit: rejects mismatched versions, and deleted records can't be updated.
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
    check(a.store.cloud == nil, "changes are not tracked while sync is off")
    var kuro = Dog(); kuro.name = "Kuro"; b.store.save(kuro)

    a.store.startCloud(zoneOwner: nil); a.sync()
    b.store.startCloud(zoneOwner: "owner"); b.fetch(reversed: true); b.sync(); a.sync()
    check(Set(a.store.dogs.map(\.name)) == ["Momo", "Kuro"] && Set(b.store.dogs.map(\.name)) == ["Momo", "Kuro"], "data from before joining is merged")
    check(b.store.events(for: momo.id).count == 1 && b.store.dog(momo.id)?.lastUpdate == t, "events and update times arrive even out of order")
    check((try? Data(contentsOf: b.store.referenceURL(ref))) == Data([1, 2, 3]), "reference photos sync")
    check(b.store.confirmed.isEmpty, "photo assignments stay on the device")
    check(b.store.record(for: "x") == nil && SyncName("ref-../../data.json") == nil, "malformed names are rejected")

    let stale = b.store.dog(momo.id)!, t2 = t + 60
    a.store.finishUpdate(dogID: momo.id, assignments: [:], at: t2); a.sync()
    var edited = stale; edited.careNotes = "two meals a day"; b.store.save(edited); b.sync(); a.sync()
    check(a.store.dog(momo.id)?.careNotes == "two meals a day" && a.store.dog(momo.id)?.lastUpdate == t2 && b.store.dog(momo.id)?.lastUpdate == t2, "editing does not overwrite the update time")

    a.store.markUpdated(momo.id); a.sync(); b.sync()
    let marked = b.store.dog(momo.id)?.lastUpdate
    a.store.undoMark(momo.id); a.sync(); b.sync()
    check(marked != nil && marked != t2 && b.store.dog(momo.id)?.lastUpdate == t2, "undoing a mark syncs")
    a.store.markUpdated(kuro.id); a.sync(); b.sync()
    let first = b.store.dog(kuro.id)?.lastUpdate
    a.store.undoMark(kuro.id); a.sync(); b.sync()
    check(first != nil && b.store.dog(kuro.id)?.lastUpdate == nil && b.store.dog(kuro.id) != nil, "undoing the first mark clears the time on the other phone")

    // Both sides edit offline: the later edit wins, whoever uploads first.
    edited.careNotes = "earlier edit"; a.store.save(edited)
    Thread.sleep(forTimeInterval: 0.01)
    edited.careNotes = "later edit"; b.store.save(edited)
    b.sync(); a.sync(); b.sync()
    check(a.store.dog(momo.id)?.careNotes == "later edit" && b.store.dog(momo.id)?.careNotes == "later edit", "later edit wins (later edit uploaded first)")
    edited.careNotes = "earlier edit"; a.store.save(edited)
    Thread.sleep(forTimeInterval: 0.01)
    edited.careNotes = "final edit"; b.store.save(edited)
    a.sync(); b.send(); b.send(); a.sync()
    check(a.store.dog(momo.id)?.careNotes == "final edit" && b.store.dog(momo.id)?.careNotes == "final edit", "later edit wins (earlier edit uploaded first)")

    // Another edit during the upload must not be lost.
    edited.careNotes = "in-flight edit 1"; a.store.save(edited)
    let inFlight = a.store.record(for: "dog-\(momo.id)")!
    edited.careNotes = "in-flight edit 2"; a.store.save(edited)
    a.store.didSave([inFlight])
    check(a.store.cloud?.dirty["dog-\(momo.id)"] != nil, "edits made during an upload are kept")
    a.sync(); b.sync()

    a.store.add(CareEvent(dogID: momo.id, kind: .pee)); b.store.add(CareEvent(dogID: momo.id, kind: .meal))
    a.sync(); b.sync(); a.sync()
    check(a.store.events(for: momo.id).count == 3 && b.store.events(for: momo.id).count == 3, "simultaneous additions are both kept")
    a.store.delete(a.store.events(for: momo.id).first { $0.kind == .walk }!); a.sync(); b.sync()
    check(!b.store.events(for: momo.id).contains { $0.kind == .walk }, "deleting an event syncs")

    a.store.add(CareEvent(dogID: momo.id, kind: .play))
    let reopened = Store(folder: base.appendingPathComponent("a"))
    check(reopened.cloud?.dirty.count == 1 && reopened.cloud?.systemFields.isEmpty == false, "pending changes survive reopening")
    a.sync(); b.sync()

    edited.careNotes = "still editing"; b.store.save(edited)
    a.store.delete(a.store.dog(momo.id)!); a.sync(); b.sync(); a.sync()
    check(a.store.dog(momo.id) == nil && b.store.dog(momo.id) == nil && b.store.events(for: momo.id).isEmpty, "deletion wins and nothing comes back")
    check(!FileManager.default.fileExists(atPath: b.store.referenceURL(ref).path), "deleting removes photos on the other phone")
    check(a.store.cloud!.dirty.isEmpty && b.store.cloud!.dirty.isEmpty, "no changes are stuck")
    b.store.stopCloud()
    check(b.store.dogs.map(\.name) == ["Kuro"] && b.store.cloud == nil, "data is kept after sync stops")
}
do { try MainActor.assumeIsolated { try run() } } catch { print("FAIL", error); failed += 1 }
exit(failed == 0 ? 0 : 1)

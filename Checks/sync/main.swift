import CoreGraphics
import Foundation
// Tests syncing between two phones with a fake server; needs no network or account.
// The Firebase requests are answered here in the documented format, so this does not prove that the real service accepts them.
var failed = 0
func check(_ ok: Bool, _ name: String) { print(ok ? "PASS" : "FAIL", name); if !ok { failed += 1 } }

/// Like Firestore: stores one version per item and never removes any.
@MainActor final class FakeServer: SyncServer {
    var items: [String: SyncItem] = [:]
    var clock = Date(timeIntervalSinceReferenceDate: 800_000_000)
    var pushes = 0, images = 0, listed = 0
    /// Runs once, while the next upload or list is on its way.
    var meanwhile: (() -> Void)?
    var refused: Set<String> = [], offlineAfter: Int?
    var reversed = false

    private func interrupt() { let work = meanwhile; meanwhile = nil; work?() }

    func changes(since: Date?) async throws -> [SyncItem] {
        let found = items.values.filter { since == nil || $0.stored!.date >= since! }
            .sorted { ($0.stored!.date < $1.stored!.date) != reversed }
            .map { item in var item = item; item.image = nil; return item }
        listed = found.count
        interrupt()
        return found
    }

    func image(_ name: String) async throws -> Data? { images += 1; return items[name]?.image }

    func push(_ item: SyncItem) async throws -> SyncItem? {
        if let left = offlineAfter { if left == 0 { throw URLError(.notConnectedToInternet) }; offlineAfter = left - 1 }
        if refused.contains(item.name) { throw SyncItemError(name: item.name, message: "refused") }
        pushes += 1
        defer { interrupt() }
        if var server = items[item.name], item.loses(to: server) { server.image = nil; return server }
        clock += 1
        var stored = item
        stored.stored = ServerTime(text: "\(clock.timeIntervalSinceReferenceDate)", date: clock)
        items[item.name] = stored
        return nil
    }
}

@MainActor func run() async throws {
    let base = URL.temporaryDirectory.appendingPathComponent("pawlog-sync-\(UUID())")
    defer { try? FileManager.default.removeItem(at: base) }
    let server = FakeServer()
    let a = Store(folder: base.appendingPathComponent("a")), b = Store(folder: base.appendingPathComponent("b"))
    func syncA() async throws { try await a.exchange(with: server) }
    func syncB() async throws { try await b.exchange(with: server) }

    var momo = Dog(); momo.name = "Momo"
    let ref = try a.writeReference(Data([1, 2, 3])); momo.referenceFiles = [ref]
    a.save(momo); a.add(CareEvent(dogID: momo.id, kind: .walk))
    let t = Date(timeIntervalSinceReferenceDate: 820_000_000.125)
    a.finishUpdate(dogID: momo.id, assignments: ["local": [momo.id]], at: t)
    try await syncA()
    check(a.cloud == nil && server.items.isEmpty, "nothing is tracked or sent while sync is off")
    var kuro = Dog(); kuro.name = "Kuro"; kuro.weekdays = [2, 4]; kuro.setSkipped(true, on: t); b.save(kuro)
    var ola = Dog(); ola.name = "Ola"; ola.isMine = true; b.save(ola)

    a.startCloud(); try await syncA()
    server.reversed = true
    b.startCloud(); try await syncB()
    server.reversed = false
    try await syncA()
    check(Set(a.dogs.map(\.name)) == ["Momo", "Kuro", "Ola"] && Set(b.dogs.map(\.name)) == ["Momo", "Kuro", "Ola"], "data from before syncing is merged")
    check(a.dog(ola.id)?.isMine == true && a.dog(kuro.id)?.isMine == false, "your own dog is known on both phones")
    check(a.dog(kuro.id)?.weekdays == [2, 4] && a.dog(kuro.id)?.isSkipped(t) == true, "weekly days and canceled days are known on both phones")
    check(b.events(for: momo.id).count == 1 && b.dog(momo.id)?.lastUpdate == t, "events and update times arrive even out of order")
    check((try? Data(contentsOf: b.referenceURL(ref))) == Data([1, 2, 3]) && server.images == 1, "reference photos sync and are downloaded once")
    check(b.confirmed.isEmpty, "photo assignments stay on the device")
    check(SyncName("ref-../../data.json") == nil, "malformed names are rejected")

    try await syncB() // What a phone uploaded comes back once.
    let pushes = server.pushes, saved = try Data(contentsOf: base.appendingPathComponent("b/data.json"))
    try await syncB(); try await syncB()
    let savedAgain = try Data(contentsOf: base.appendingPathComponent("b/data.json"))
    check(server.pushes == pushes && server.images == 1 && savedAgain == saved, "syncing without changes does nothing")

    let stale = b.dog(momo.id)!, t2 = t + 60
    a.finishUpdate(dogID: momo.id, assignments: [:], at: t2); try await syncA()
    var edited = stale; edited.careNotes = "two meals a day"; b.save(edited); try await syncB(); try await syncA()
    check(a.dog(momo.id)?.careNotes == "two meals a day" && a.dog(momo.id)?.lastUpdate == t2 && b.dog(momo.id)?.lastUpdate == t2, "editing does not overwrite the update time")

    check(a.dog(momo.id)?.ownUpdate == t2 && b.dog(momo.id)!.ownUpdate == nil, "an update from the other phone is not this phone's own")
    var staying = b.dog(momo.id)!; staying.stayStart = t - 3 * 86_400
    check(staying.photosSince(now: t2 + 60) < t, "photos taken before the other phone's update are still offered")
    b.finishUpdate(dogID: momo.id, assignments: [:], at: t); try await syncB(); try await syncA()
    check(b.dog(momo.id)?.ownUpdate == t && b.dog(momo.id)?.lastUpdate == t2 && a.dog(momo.id)?.ownUpdate == t2, "confirming after a newer update from the other phone still moves this phone's own time")

    a.markUpdated(momo.id); try await syncA(); try await syncB()
    let marked = b.dog(momo.id)?.lastUpdate
    a.undoMark(momo.id); try await syncA(); try await syncB()
    check(marked != nil && marked != t2 && b.dog(momo.id)?.lastUpdate == t2, "undoing a mark syncs")
    a.markUpdated(kuro.id); try await syncA(); try await syncB()
    let first = b.dog(kuro.id)?.lastUpdate
    a.undoMark(kuro.id); try await syncA(); try await syncB()
    check(first != nil && b.dog(kuro.id)?.lastUpdate == nil && b.dog(kuro.id) != nil, "undoing the first mark clears the time on the other phone")

    // Both sides edit offline: the later edit wins, whoever uploads first.
    func pause() async throws { try await Task.sleep(for: .milliseconds(10)) }
    edited.careNotes = "earlier edit"; a.save(edited); try await pause()
    edited.careNotes = "later edit"; b.save(edited)
    try await syncB(); try await syncA(); try await syncB()
    check(a.dog(momo.id)?.careNotes == "later edit" && b.dog(momo.id)?.careNotes == "later edit", "later edit wins (later edit uploaded first)")
    edited.careNotes = "earlier edit"; a.save(edited); try await pause()
    edited.careNotes = "final edit"; b.save(edited)
    try await syncA(); try await syncB(); try await syncA()
    check(a.dog(momo.id)?.careNotes == "final edit" && b.dog(momo.id)?.careNotes == "final edit", "later edit wins (earlier edit uploaded first)")

    // The other phone uploads between this phone's download and upload.
    edited.careNotes = "older, uploaded late"; a.save(edited); try await pause()
    var newer = edited; newer.careNotes = "newer, uploaded first"
    b.save(newer)
    let fromB = b.item(for: "dog-\(momo.id)")!
    server.meanwhile = { server.clock += 1; var item = fromB; item.stored = ServerTime(text: "\(server.clock)", date: server.clock); server.items[item.name] = item }
    try await syncA()
    check(a.dog(momo.id)?.careNotes == "newer, uploaded first" && a.cloud!.dirty.isEmpty, "a newer version found while uploading is kept")
    try await syncB()

    // Edits during a request must not be lost.
    edited.careNotes = "in-flight edit 1"; a.save(edited)
    try await syncAWithEdit()
    func syncAWithEdit() async throws {
        server.meanwhile = { server.meanwhile = { edited.careNotes = "in-flight edit 2"; a.save(edited) } }
        try await syncA()
    }
    check(a.cloud?.dirty["dog-\(momo.id)"] != nil && a.dog(momo.id)?.careNotes == "in-flight edit 2", "edits made during an upload are kept")
    b.add(CareEvent(dogID: kuro.id, kind: .rest)); try await syncB()
    server.meanwhile = { edited.careNotes = "edit during download"; a.save(edited) }
    try await syncA(); try await syncB()
    check(b.dog(momo.id)?.careNotes == "edit during download" && a.events(for: kuro.id).count == 1, "edits made during a download are kept and sent")

    a.add(CareEvent(dogID: momo.id, kind: .pee)); b.add(CareEvent(dogID: momo.id, kind: .meal))
    try await syncA(); try await syncB(); try await syncA()
    check(a.events(for: momo.id).count == 3 && b.events(for: momo.id).count == 3, "simultaneous additions are both kept")
    a.delete(a.events(for: momo.id).first { $0.kind == .walk }!); try await syncA(); try await syncB()
    check(!b.events(for: momo.id).contains { $0.kind == .walk }, "deleting an event syncs")

    a.add(CareEvent(dogID: momo.id, kind: .play))
    let reopened = Store(folder: base.appendingPathComponent("a"))
    check(reopened.cloud?.dirty.count == 1 && reopened.cloud?.cursor != nil, "pending changes survive reopening")
    try await syncA(); try await syncB()

    // One bad item, and losing the connection halfway.
    let bad = CareEvent(dogID: momo.id, kind: .note), good = CareEvent(dogID: momo.id, kind: .rest)
    a.add(bad); a.add(good); server.refused = ["event-\(bad.id)"]
    var refused = false
    do { try await syncA() } catch is SyncItemError { refused = true }
    check(refused && server.items["event-\(good.id)"] != nil && a.cloud!.dirty.count == 1, "one refused item does not hold up the others")
    server.refused = []; try await syncA()
    a.add(CareEvent(dogID: momo.id, kind: .meal)); a.add(CareEvent(dogID: momo.id, kind: .meal)); server.offlineAfter = 1
    var offline = false
    do { try await syncA() } catch is URLError { offline = true }
    let left = a.cloud!.dirty.count
    server.offlineAfter = nil; try await syncA(); try await syncB()
    check(offline && left == 1 && b.events(for: momo.id).count == a.events(for: momo.id).count, "an interrupted upload continues where it stopped")

    // A write that becomes visible late, with a time before the cursor.
    let late = CareEvent(dogID: kuro.id, kind: .walk)
    let lateTime = a.cloud!.cursor! - 60
    server.items["event-\(late.id)"] = SyncItem(name: "event-\(late.id)", modified: .now, body: try JSONEncoder().encode(late), stored: ServerTime(text: "late", date: lateTime))
    try await syncA()
    check(a.event(late.id) != nil, "a write that becomes visible late is still received")
    server.clock += 3600; a.add(CareEvent(dogID: kuro.id, kind: .meal)); try await syncA(); try await syncA(); try await syncA()
    check(server.listed == 1 && a.cloud!.recent.count == 1, "only recent items are listed again")
    try await syncB()

    // Deleting wins, also over photos added at the same time, and photos leave the server.
    let ref2 = try b.writeReference(Data([4])); edited = b.dog(momo.id)!
    edited.referenceFiles.append(ref2); edited.careNotes = "still editing"; b.save(edited)
    a.delete(a.dog(momo.id)!); try await syncA(); try await syncB(); try await syncA()
    check(a.dog(momo.id) == nil && b.dog(momo.id) == nil && b.events(for: momo.id).isEmpty, "deletion wins and nothing comes back")
    check(!FileManager.default.fileExists(atPath: b.referenceURL(ref).path), "deleting removes photos on the other phone")
    check(server.items[ref]?.deleted == true && server.items[ref]?.image == nil && server.items["dog-\(momo.id)"]?.body == nil, "deleted content is removed from the server")
    check(a.cloud!.dirty.isEmpty && b.cloud!.dirty.isEmpty, "no changes are stuck")

    // Stopping while a request is on its way.
    b.add(CareEvent(dogID: kuro.id, kind: .play))
    let events = b.events(for: kuro.id).count
    server.meanwhile = { b.stopCloud() }
    try await syncB()
    check(b.cloud == nil && Set(b.dogs.map(\.name)) == ["Kuro", "Ola"] && b.events(for: kuro.id).count == events, "data is kept after sync stops")
    a.delete(a.events(for: kuro.id).first { $0.kind == .rest }!); try await syncA()
    b.startCloud(); try await syncB(); try await syncA()
    check(!b.events(for: kuro.id).contains { $0.kind == .rest } && b.events(for: kuro.id).count == a.events(for: kuro.id).count, "starting again does not bring back what was deleted meanwhile")

    // Days on which you take no dogs.
    func dayOff(_ weeks: Int) -> DayOff { DayOff(Calendar.current.date(byAdding: .day, value: 7 * weeks, to: kuroDay)!) }
    let kuroDay = Calendar.current.nextDate(after: .now, matching: DateComponents(weekday: 2), matchingPolicy: .nextTime)!
    func kuroComes(_ store: Store, _ weeks: Int) -> Bool { store.dog(kuro.id)!.comes(on: dayOff(weeks).date()!) }
    a.addDaysOff([dayOff(0), dayOff(1)]); try await syncA(); try await syncB()
    check(b.daysOff == [dayOff(0), dayOff(1)] && !kuroComes(a, 0) && !kuroComes(b, 1) && kuroComes(b, 2), "days off and the visits they cancel are known on both phones")
    b.removeDaysOff([dayOff(0)], restoringVisits: true); b.removeDaysOff([dayOff(1)], restoringVisits: false); try await syncB(); try await syncA()
    check(a.daysOff.isEmpty && kuroComes(a, 0) && !kuroComes(a, 1), "taking days back syncs, and visits return only if asked")
    a.addDaysOff([dayOff(0)]); try await syncA(); try await syncB()
    check(b.daysOff == [dayOff(0)], "a day taken back can be chosen again")
    var hana = Dog(); hana.name = "Hana"; hana.weekdays = [2]; hana.stayStart = .now
    b.save(hana); a.addDaysOff([dayOff(3)])
    try await syncA(); try await syncB(); try await syncA()
    check(!a.dog(hana.id)!.comes(on: dayOff(3).date()!) && !b.dog(hana.id)!.comes(on: dayOff(3).date()!) && !b.dog(hana.id)!.comes(on: dayOff(0).date()!)
          && a.cloud!.dirty.isEmpty && b.cloud!.dirty.isEmpty, "a weekly dog added while the other phone takes the day off is canceled on both")

    // An older version passed over days off and moved on.
    let fileB = base.appendingPathComponent("b/data.json")
    var old = try JSONSerialization.jsonObject(with: Data(contentsOf: fileB)) as! [String: Any]
    old["daysOff"] = nil
    var oldCloud = old["cloud"] as! [String: Any]; oldCloud["knowsDaysOff"] = nil; old["cloud"] = oldCloud
    try JSONSerialization.data(withJSONObject: old).write(to: fileB)
    let updated = Store(folder: base.appendingPathComponent("b"))
    check(updated.canSave && updated.daysOff.isEmpty, "data from before days off can still be read")
    try await updated.exchange(with: server)
    check(updated.daysOff == [dayOff(0), dayOff(3)] && updated.dogs.count == b.dogs.count, "days off set before the other phone was updated still arrive")

    // The format sent to Firestore.
    var item = SyncItem(name: "dog-\(momo.id)", modified: t + 0.123456789, body: Data([0, 255]), date: t)
    var document: [String: Any] = ["name": "projects/p/databases/(default)/documents/items/\(item.name)", "fields": FirebaseDocument.fields(item)]
    document = try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: document)) as! [String: Any]
    check(FirebaseDocument.item(document) == item, "items survive conversion exactly")
    item = SyncItem(name: "x", modified: .distantPast, deleted: true)
    check(FirebaseDocument.fields(item).keys.sorted() == ["deleted", "modified"], "deleted items carry no content")
    let whole = FirebaseDocument.time("2026-12-31T10:00:00Z")!.date
    check(FirebaseDocument.time("2026-12-31T10:00:00.5Z")?.date == whole + 0.5 && abs(FirebaseDocument.time("2026-12-31T10:00:00.123456789Z")!.date.timeIntervalSince(whole) - 0.123456789) < 1e-6
          && FirebaseDocument.time("yesterday") == nil && FirebaseDocument.text(of: whole + 0.25) == "2026-12-31T10:00:00.250Z", "server times are read with any number of decimals")
}
/// Answers the app's requests in place of Firebase.
final class FakeNetwork: URLProtocol {
    struct Request {
        var method: String, url: URL, token: String?, json: [String: Any], text: String
        var form: [String: String] { Dictionary(uniqueKeysWithValues: URLComponents(string: "?\(text)")!.queryItems!.map { ($0.name, $0.value!) }) }
    }
    nonisolated(unsafe) static var requests: [Request] = []
    nonisolated(unsafe) static var answer: (Request) -> (Int, Any) = { _ in (500, [:]) }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body.append(contentsOf: buffer[..<count]) }
        }
        let seen = Request(method: request.httpMethod!, url: request.url!, token: request.value(forHTTPHeaderField: "Authorization"),
                           json: (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:], text: String(decoding: body, as: UTF8.self))
        Self.requests.append(seen)
        let (code, reply) = Self.answer(seen)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: seen.url, statusCode: code, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: reply))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class Saved: @unchecked Sendable { var sessions: [FirebaseSession?] = [] }

func firebaseChecks() async throws {
    let settings = URLSessionConfiguration.ephemeral
    settings.protocolClasses = [FakeNetwork.self]
    let saved = Saved()
    let server = FirebaseServer(config: FirebaseConfig(projectID: "p", apiKey: "key"), session: nil, network: settings) { saved.sessions.append($0) }
    func failure(_ work: () async throws -> Void) async -> FirebaseError? {
        do { try await work(); return nil } catch { return error as? FirebaseError }
    }
    func problem(_ code: Int, _ status: String, _ message: String) -> (Int, Any) { (code, ["error": ["code": code, "status": status, "message": message]]) }
    let documents = "projects/p/databases/(default)/documents"
    func document(_ item: SyncItem, _ stored: String = "2026-12-31T10:00:00.123456Z") -> [String: Any] {
        var fields = FirebaseDocument.fields(item)
        fields["stored"] = ["timestampValue": stored]
        return ["name": "\(documents)/items/\(item.name)", "fields": fields, "updateTime": stored]
    }

    let signedOut = await failure { _ = try await server.changes(since: nil) }
    check(signedOut == .signedOut && FakeNetwork.requests.isEmpty, "nothing is requested without signing in")
    let google = GoogleSignIn(clientID: "123-abc.apps.googleusercontent.com")
    let asked = Dictionary(uniqueKeysWithValues: URLComponents(url: google.url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
    check(google.scheme == "com.googleusercontent.apps.123-abc" && asked["redirect_uri"] == "com.googleusercontent.apps.123-abc:/oauth2redirect"
          && asked["state"] == google.state && asked["code_challenge"]?.count == 43 && asked["code_challenge"] != google.verifier && google.verifier.count == 43
          && !google.url.absoluteString.contains(google.verifier), "Google is asked for a code without revealing the verifier")
    func callback(_ query: String) -> URL { URL(string: "\(google.redirect)?\(query)")! }
    check(google.code(from: callback("state=\(google.state)&code=4%2Fxyz")) == "4/xyz" && google.code(from: callback("state=other&code=1")) == nil
          && google.code(from: callback("state=\(google.state)&error=access_denied")) == nil, "only the answer to this request is accepted")
    FakeNetwork.answer = { _ in (400, ["error": "invalid_grant", "error_description": "Bad Request"]) }
    let stale = await failure { try await server.signIn(google, code: "old") }
    FakeNetwork.answer = { $0.url.host() == "oauth2.googleapis.com" ? (200, ["id_token": "g"]) : problem(400, "INVALID_ARGUMENT", "OPERATION_NOT_ALLOWED : The identity provider configuration is not found.") }
    let disabled = await failure { try await server.signIn(google, code: "1") }
    check(stale == .other("Bad Request") && disabled == .signInDisabled && saved.sessions.isEmpty, "sign-in problems are recognized")
    FakeNetwork.requests = []
    FakeNetwork.answer = { $0.url.host() == "oauth2.googleapis.com" ? (200, ["id_token": "g.h.i"])
        : (200, ["idToken": "t1", "refreshToken": "r1", "expiresIn": "3600", "email": "a@example.com"]) }
    let email = try await server.signIn(google, code: "4/x+y")
    let form = FakeNetwork.requests[0].form
    check(form["code"] == "4/x+y" && !FakeNetwork.requests[0].text.contains("+") && form["code_verifier"] == google.verifier && form["redirect_uri"] == google.redirect
          && FakeNetwork.requests[1].json["postBody"] as? String == "id_token=g.h.i&providerId=google.com", "the code is exchanged for a Firebase session")
    check(email == "a@example.com" && saved.sessions == [FirebaseSession(email: "a@example.com", refreshToken: "r1")], "the session is saved with its account")

    // The token stops working early.
    FakeNetwork.requests = []
    FakeNetwork.answer = { request in
        if request.url.host()!.hasPrefix("securetoken") { return (200, ["id_token": "t2", "refresh_token": "r2", "expires_in": "3600"]) }
        return request.token == "Bearer t2" ? (200, [["readTime": "2026-12-31T10:00:00Z"]]) : problem(401, "UNAUTHENTICATED", "expired")
    }
    let none = try await server.changes(since: nil)
    check(none.isEmpty && FakeNetwork.requests.map(\.token) == ["Bearer t1", nil, "Bearer t2"] && saved.sessions.last??.refreshToken == "r2", "an expired token is renewed")

    // More items than fit on one page.
    let many300 = (0..<300).map { document(SyncItem(name: "event-\($0)", modified: .now)) }
    FakeNetwork.requests = []
    FakeNetwork.answer = { request in
        let query = request.json["structuredQuery"] as! [String: Any]
        return (200, query["startAt"] == nil ? many300.map { ["document": $0] } : [["document": document(SyncItem(name: "event-last", modified: .now))]])
    }
    let listed = try await server.changes(since: Date(timeIntervalSince1970: 0))
    let second = FakeNetwork.requests.last!.json["structuredQuery"] as! [String: Any]
    let start = (second["startAt"] as! [String: Any])["values"] as! [[String: String]]
    check(listed.count == 301 && start == [["timestampValue": "2026-12-31T10:00:00.123456Z"], ["referenceValue": "\(documents)/items/event-299"]] && second["where"] != nil, "long lists continue where the last page ended")
    check(!String(describing: second["select"]!).contains("image"), "images are left out of lists")

    // Uploading: a new item, then one the other phone changes at the same moment.
    let mine = SyncItem(name: "dog-1", modified: Date(timeIntervalSinceReferenceDate: 100), body: Data([1]))
    let missing = problem(404, "NOT_FOUND", "Document \"\(documents)/items/dog-1\" not found.")
    FakeNetwork.requests = []
    FakeNetwork.answer = { $0.method == "GET" ? missing : (200, ["commitTime": "x"]) }
    let new = try await server.push(mine)
    func condition(_ request: FakeNetwork.Request) -> [String: Any] { (request.json["writes"] as! [[String: Any]])[0]["currentDocument"] as! [String: Any] }
    check(new == nil && condition(FakeNetwork.requests.last!)["exists"] as? Bool == false, "a new item is stored only if there is none yet")
    var older = mine, newer = mine
    older.modified -= 50; newer.modified += 50; newer.body = Data([2])
    var commits = 0
    FakeNetwork.answer = { request in
        if request.method == "GET" { return (200, document(commits == 0 ? older : newer)) }
        commits += 1
        return problem(400, "FAILED_PRECONDITION", "changed")
    }
    let winner = try await server.push(mine)
    check(commits == 1 && winner?.body == Data([2]) && condition(FakeNetwork.requests.last { $0.method == "POST" }!)["updateTime"] != nil, "an item changed by the other phone during the upload is compared again")
    FakeNetwork.answer = { $0.method == "GET" ? missing : problem(400, "INVALID_ARGUMENT", "too large") }
    var refused = false
    do { _ = try await server.push(mine) } catch is SyncItemError { refused = true }
    check(refused, "a refused item is reported by itself")

    // A photo over the limit.
    let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 4096, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
    for i in 0..<(4096 * 1024) { pixels[i] = .random(in: 0...255) }
    var photo = SyncItem(name: "ref-1", modified: .now); photo.image = ImageTools.jpeg(context.makeImage()!)!
    FakeNetwork.requests = []
    FakeNetwork.answer = { $0.method == "GET" ? missing : (200, [:]) }
    _ = try await server.push(photo)
    let sent = ((FakeNetwork.requests.last!.json["writes"] as! [[String: Any]])[0]["update"] as! [String: Any])
    let size = FirebaseDocument.data(sent, "image")!.count
    check(photo.image!.count > FirebaseServer.imageLimit && size <= FirebaseServer.imageLimit && size > 50_000, "a photo that is too large is scaled down")

    FakeNetwork.answer = { _ in problem(403, "PERMISSION_DENIED", "Missing or insufficient permissions.") }
    let denied = await failure { _ = try await server.changes(since: nil) }
    FakeNetwork.answer = { _ in (404, [["error": ["code": 404, "status": "NOT_FOUND", "message": "The database (default) does not exist for project p"]]]) }
    let noDatabase = await failure { _ = try await server.changes(since: nil) }
    FakeNetwork.answer = { _ in problem(429, "RESOURCE_EXHAUSTED", "Quota exceeded.") }
    let quota = await failure { _ = try await server.changes(since: nil) }
    check(denied == .notAllowed && noDatabase == .noDatabase && quota == .quotaExceeded, "setup and quota problems are recognized")
    FakeNetwork.answer = { $0.url.host()!.hasPrefix("securetoken") ? problem(400, "INVALID_ARGUMENT", "TOKEN_EXPIRED") : problem(401, "UNAUTHENTICATED", "expired") }
    let ended = await failure { _ = try await server.changes(since: nil) }
    check(ended == .signedOut && saved.sessions.last! == nil, "a session that has ended asks to sign in again")
}

@MainActor func archiveChecks() async throws {
    let base = URL.temporaryDirectory.appendingPathComponent("pawlog-archive-\(UUID())")
    defer { try? FileManager.default.removeItem(at: base) }
    let server = FakeServer()
    let a = Store(folder: base.appendingPathComponent("a")), b = Store(folder: base.appendingPathComponent("b"))
    let folderA = base.appendingPathComponent("a")
    a.startCloud(); b.startCloud()
    func sync() async throws { try await a.exchange(with: server); try await b.exchange(with: server); try await a.exchange(with: server) }
    let dayLength: TimeInterval = 86_400

    var first = Dog(); first.name = "Momo"; first.stayStart = .now - 20 * dayLength; first.stayEnd = .now - 18 * dayLength
    let ref = try a.writeReference(Data([1, 2, 3])); first.referenceFiles = [ref]; a.save(first)
    let copies = a.copyReferences([ref, "ref-missing.jpg"])
    let second = ArchivedDog.all(a.dogs)[0].filling(Dog(), photos: copies); a.save(second)
    check(copies.count == 1 && copies != [ref] && ArchivedDog.all(a.dogs).count == 1, "another stay uses copies of the photos and the same entry")
    try await sync()
    check(ArchivedDog.all(b.dogs).map(\.visits.count) == [2], "the other phone knows both stays are the same dog")
    a.delete(a.dog(first.id)!); try await sync()
    check((try? Data(contentsOf: b.referenceURL(copies[0]))) == Data([1, 2, 3]) && ArchivedDog.all(b.dogs).map(\.id) == [first.id], "deleting one stay keeps the photos of the other and its entry")

    var twin = Dog(); twin.name = "Momo"; twin.stayStart = .now - 9 * dayLength; twin.stayEnd = .now - 8 * dayLength; b.save(twin); try await sync()
    check(ArchivedDog.all(a.dogs).count == 2, "dogs with the same name stay apart")
    a.merge(a.dog(twin.id)!.entryID, into: first.id); try await sync()
    check(ArchivedDog.all(b.dogs).count == 1, "merging syncs")
    b.separate(twin.id); try await sync()
    check(ArchivedDog.all(a.dogs).count == 2 && a.dogs.count == 2, "merged dogs can be separated")

    let open = a.dog(twin.id)!
    var later = open; later.stayStart = .now + 5 * dayLength; later.stayEnd = .now + 6 * dayLength; b.save(later); try await sync()
    var renamed = open; renamed.stayStart = later.stayStart; renamed.stayEnd = later.stayEnd; renamed.name = "Momo 2"; a.save(renamed); try await sync()
    check(b.dog(twin.id)?.name == "Momo 2" && b.dog(twin.id)?.pastStays?.count == 1, "an edit begun before keeps the visits recorded meanwhile")

    a.merge(a.dog(twin.id)!.entryID, into: first.id); try await sync()
    let entry = ArchivedDog.all(a.dogs)[0], before = entry.profile
    var profile = before; profile.name = "Mo"; profile.careNotes = "pills"
    let new = try a.writeReference(Data([7])); profile.referenceFiles.append(new)
    a.saveProfile(profile, editedFrom: before, of: entry.id); a.removeReference(new); try await sync()
    func photos(_ store: Store, _ dog: Dog) -> [Data?] { dog.referenceFiles.map { try? Data(contentsOf: store.referenceURL($0)) } }
    let expected = before.referenceFiles.map { try? Data(contentsOf: a.referenceURL($0)) } + [Data([7])]
    check(b.dogs.count == 2 && b.dogs.allSatisfy { $0.name == "Mo" && $0.careNotes == "pills" && photos(b, $0) == expected }, "editing a dog in the archive changes all its stays on both phones")
    check(Set(b.dogs.flatMap(\.referenceFiles)).count == expected.count * 2 && b.dogs.contains { Set(before.referenceFiles).isSubset(of: $0.referenceFiles) }, "each stay has its own files, and those it had are kept")
    check(b.dog(twin.id)?.stayStart == a.dog(twin.id)?.stayStart && b.dog(twin.id)?.pastStays?.count == 1, "editing a dog in the archive leaves the visits alone")
    var one = b.dog(twin.id)!; one.updateIntervalHours = 3; one.referenceFiles.removeLast(); b.save(one); try await sync()
    check(a.dogs.allSatisfy { $0.updateIntervalHours == 3 && photos(a, $0) == Array(expected.dropLast()) }, "editing the dog on one stay changes the others too")
    let files = try FileManager.default.contentsOfDirectory(atPath: folderA.path).filter(SyncName.isPhoto)
    check(Set(files) == Set(a.dogs.flatMap(\.referenceFiles)), "no photo files are left behind")
    a.deleteEntry(entry.id); try await sync()
    check(a.dogs.isEmpty && b.dogs.isEmpty, "deleting a dog in the archive deletes all its stays on both phones")
}
do { try await run(); try await archiveChecks(); try await firebaseChecks() } catch { print("FAIL", error); failed += 1 }
exit(failed == 0 ? 0 : 1)

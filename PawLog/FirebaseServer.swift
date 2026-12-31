import Foundation

/// Which Firebase project to use, read from the GoogleService-Info.plist downloaded from the Firebase console.
struct FirebaseConfig: Sendable {
    var projectID: String
    var apiKey: String
    /// Identifies the app to Google sign-in. nil if the file was downloaded before Google sign-in was turned on.
    var googleClientID: String?
    var signInBase = "https://identitytoolkit.googleapis.com"
    var tokenBase = "https://securetoken.googleapis.com"
    var firestoreBase = "https://firestore.googleapis.com"

    init(projectID: String, apiKey: String, googleClientID: String? = nil) {
        self.projectID = projectID
        self.apiKey = apiKey
        self.googleClientID = googleClientID
    }

    /// nil if the file is missing, which means sync has not been set up.
    init?(bundle: Bundle = .main) {
        guard let url = bundle.url(forResource: "GoogleService-Info", withExtension: "plist"), let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let project = plist["PROJECT_ID"] as? String, let key = plist["API_KEY"] as? String else { return nil }
        self.init(projectID: project, apiKey: key, googleClientID: plist["CLIENT_ID"] as? String)
    }
}

/// A signed-in account. The refresh token stays valid until the account is disabled or removed in Firebase.
struct FirebaseSession: Codable, Equatable, Sendable {
    var email: String
    var refreshToken: String
}

enum FirebaseError: Error, Equatable {
    case tooManyAttempts, signInDisabled, noGoogleClient, signedOut, notAllowed, noDatabase, quotaExceeded
    case other(String)
}

/// Firebase sign-in and Firestore through their REST interfaces, which avoids adding the large Firebase packages to the app.
///
/// Every item is one document in the `items` collection. `firestore.rules` limits access to the two accounts.
actor FirebaseServer: SyncServer {
    static let collection = "items"
    /// Firestore allows 1 MiB per document, including field names.
    static let imageLimit = 900_000
    private static let pageSize = 300

    private let config: FirebaseConfig
    private let network: URLSession
    private var session: FirebaseSession?
    private var token: (text: String, expires: Date)?
    /// Called when the session must be saved, or removed if nil.
    private let onSession: @Sendable (FirebaseSession?) -> Void

    init(config: FirebaseConfig, session: FirebaseSession?, network settings: URLSessionConfiguration = .ephemeral, onSession: @escaping @Sendable (FirebaseSession?) -> Void) {
        self.config = config
        self.session = session
        self.onSession = onSession
        settings.timeoutIntervalForRequest = 30
        network = URLSession(configuration: settings)
    }

    // MARK: - Sign-in

    /// Exchanges the code from Google for a Firebase session. Returns the account's email address.
    @discardableResult
    func signIn(_ google: GoogleSignIn, code: String) async throws -> String {
        let granted = try await send("POST", "https://oauth2.googleapis.com/token", body: .form([
            ("client_id", google.clientID), ("code", code), ("code_verifier", google.verifier),
            ("grant_type", "authorization_code"), ("redirect_uri", google.redirect)
        ]))
        guard let proof = (granted as? [String: Any])?["id_token"] as? String else { throw FirebaseError.other("Google") }
        let reply = try await send("POST", "\(config.signInBase)/v1/accounts:signInWithIdp", queryItems: [("key", config.apiKey)], body: .json([
            "postBody": "id_token=\(proof)&providerId=google.com", "requestUri": "http://localhost", "returnSecureToken": true
        ]))
        guard let reply = reply as? [String: Any], let id = reply["idToken"] as? String, let email = reply["email"] as? String,
              let refresh = reply["refreshToken"] as? String else { throw FirebaseError.other("sign-in") }
        keep(id, expiresIn: reply["expiresIn"])
        session = FirebaseSession(email: email, refreshToken: refresh)
        onSession(session)
        return email
    }

    func signOut() {
        session = nil
        token = nil
        onSession(nil)
    }

    private func keep(_ id: String, expiresIn: Any?) {
        let seconds = (expiresIn as? String).flatMap(Double.init) ?? 3600
        // Renew a little early, so it doesn't expire on the way.
        token = (id, .now + max(seconds - 120, 30))
    }

    private func idToken() async throws -> String {
        if let token, token.expires > .now { return token.text }
        guard let current = session else { throw FirebaseError.signedOut }
        let reply: Any
        do {
            reply = try await send("POST", "\(config.tokenBase)/v1/token", queryItems: [("key", config.apiKey)],
                                   body: .form([("grant_type", "refresh_token"), ("refresh_token", current.refreshToken)]))
        } catch FirebaseError.signedOut {
            // A sign-in may have replaced the session meanwhile.
            if session == current { signOut() }
            throw FirebaseError.signedOut
        }
        guard session == current else { throw CancellationError() }
        guard let reply = reply as? [String: Any], let id = reply["id_token"] as? String else { throw FirebaseError.other("token") }
        keep(id, expiresIn: reply["expires_in"])
        if let refresh = reply["refresh_token"] as? String, refresh != current.refreshToken {
            session?.refreshToken = refresh
            onSession(session)
        }
        return id
    }

    // MARK: - Items

    private var documents: String { "projects/\(config.projectID)/databases/(default)/documents" }
    private func path(_ name: String) -> String { "\(documents)/\(Self.collection)/\(name)" }

    func changes(since: Date?) async throws -> [SyncItem] {
        var items: [SyncItem] = [], after: [[String: Any]]?
        while true {
            var query: [String: Any] = [
                "from": [["collectionId": Self.collection]],
                "select": ["fields": FirebaseDocument.listedFields.map { ["fieldPath": $0] }],
                "orderBy": ["stored", "__name__"].map { ["field": ["fieldPath": $0], "direction": "ASCENDING"] as [String: Any] },
                "limit": Self.pageSize
            ]
            if let since {
                query["where"] = ["fieldFilter": ["field": ["fieldPath": "stored"], "op": "GREATER_THAN_OR_EQUAL",
                                                  "value": ["timestampValue": FirebaseDocument.text(of: since)]]]
            }
            if let after { query["startAt"] = ["values": after, "before": false] }
            let reply = try await call("POST", "\(documents):runQuery", json: ["structuredQuery": query])
            let page = (reply as? [[String: Any]] ?? []).compactMap { $0["document"] as? [String: Any] }
            items += page.compactMap(FirebaseDocument.item)
            guard page.count == Self.pageSize, let last = page.last, let name = last["name"] as? String,
                  let stored = (last["fields"] as? [String: Any])?["stored"] else { return items }
            after = [stored as? [String: Any] ?? [:], ["referenceValue": name]]
        }
    }

    func image(_ name: String) async throws -> Data? {
        try await document(name, fields: ["image"]).flatMap { FirebaseDocument.data($0, "image") }
    }

    func push(_ item: SyncItem) async throws -> SyncItem? {
        var item = item
        if let image = item.image, image.count > Self.imageLimit {
            guard let smaller = ImageTools.shrink(image, toBytes: Self.imageLimit) else {
                throw SyncItemError(name: item.name, message: "有一張參考照片無法壓縮，沒有上傳。")
            }
            item.image = smaller
        }
        for _ in 0..<4 {
            let existing = try await document(item.name, fields: FirebaseDocument.listedFields)
            if let existing, let server = FirebaseDocument.item(existing), item.loses(to: server) { return server }
            // Store only if nobody else wrote it since it was read.
            let condition: [String: Any] = existing.flatMap { $0["updateTime"] }.map { ["updateTime": $0] } ?? ["exists": false]
            do {
                _ = try await call("POST", "\(documents):commit", json: ["writes": [[
                    "update": ["name": path(item.name), "fields": FirebaseDocument.fields(item)],
                    "updateTransforms": [["fieldPath": "stored", "setToServerValue": "REQUEST_TIME"]],
                    "currentDocument": condition
                ]]])
                return nil
            } catch is Conflict { continue }
            catch let error as Rejected { throw SyncItemError(name: item.name, message: "有一筆資料無法上傳：\(error.message)") }
        }
        throw FirebaseError.other("conflict")
    }

    private func document(_ name: String, fields: [String]) async throws -> [String: Any]? {
        do {
            return try await call("GET", path(name), fields: fields) as? [String: Any]
        } catch is Missing { return nil }
    }

    // MARK: - Requests

    /// The other phone wrote the document at the same time.
    private struct Conflict: Error {}
    private struct Missing: Error {}
    private struct Rejected: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    /// A Firestore request with the current account. Renews the token once if the server no longer accepts it.
    private func call(_ method: String, _ path: String, fields: [String] = [], json: [String: Any]? = nil) async throws -> Any {
        let url = "\(config.firestoreBase)/v1/\(path)", query = fields.map { ("mask.fieldPaths", $0) }, body = json.map(Body.json)
        do {
            return try await send(method, url, queryItems: query, body: body, token: try await idToken())
        } catch FirebaseError.signedOut where session != nil {
            token = nil
            return try await send(method, url, queryItems: query, body: body, token: try await idToken())
        }
    }

    private enum Body {
        case json([String: Any]), form([(String, String)])
    }

    private func send(_ method: String, _ url: String, queryItems: [(String, String)] = [], body: Body? = nil, token: String? = nil) async throws -> Any {
        guard var parts = URLComponents(string: url) else { throw FirebaseError.other("address") }
        if !queryItems.isEmpty { parts.queryItems = queryItems.map { URLQueryItem(name: $0.0, value: $0.1) } }
        guard let address = parts.url else { throw FirebaseError.other("address") }
        var request = URLRequest(url: address)
        request.httpMethod = method
        switch body {
        case .json(let json):
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        case .form(let fields):
            var form = URLComponents()
            form.queryItems = fields.map { URLQueryItem(name: $0.0, value: $0.1) }
            // A plus sign would be read as a space.
            request.httpBody = Data((form.percentEncodedQuery ?? "").replacing("+", with: "%2B").utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        case nil: break
        }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        // Needed if the project's key is limited to this app.
        if let bundle = Bundle.main.bundleIdentifier { request.setValue(bundle, forHTTPHeaderField: "X-Ios-Bundle-Identifier") }
        let (data, response) = try await network.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let reply = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        guard code == 200 else { throw Self.failure(code, reply) }
        return reply ?? [:]
    }

    static func failure(_ code: Int, _ reply: Any?) -> Error {
        // runQuery reports errors inside a list.
        let body = (reply as? [[String: Any]])?.first ?? reply as? [String: Any]
        let error = body?["error"] as? [String: Any]
        // Google's own sign-in puts the explanation next to a short code.
        let message = error?["message"] as? String ?? body?["error_description"] as? String ?? body?["error"] as? String ?? "HTTP \(code)", status = error?["status"] as? String ?? ""
        // Sign-in errors look like "TOO_MANY_ATTEMPTS_TRY_LATER : explanation".
        switch message.split(separator: " ").first.map(String.init) ?? "" {
        case "TOO_MANY_ATTEMPTS_TRY_LATER": return FirebaseError.tooManyAttempts
        case "OPERATION_NOT_ALLOWED", "CONFIGURATION_NOT_FOUND": return FirebaseError.signInDisabled
        case "TOKEN_EXPIRED", "USER_DISABLED", "USER_NOT_FOUND", "INVALID_REFRESH_TOKEN": return FirebaseError.signedOut
        default: break
        }
        switch (code, status) {
        case (401, _): return FirebaseError.signedOut
        case (403, _): return message.contains("has not been used") ? FirebaseError.noDatabase : FirebaseError.notAllowed
        case (429, _): return FirebaseError.quotaExceeded
        case (409, _), (_, "FAILED_PRECONDITION"), (_, "ABORTED"): return Conflict()
        // A missing document and a missing database have the same status.
        case (404, _): return message.contains("does not exist") ? FirebaseError.noDatabase : Missing()
        case (400, "INVALID_ARGUMENT"): return Rejected(message: message)
        default: return FirebaseError.other(message)
        }
    }
}

/// Converts between items and Firestore's typed JSON.
enum FirebaseDocument {
    /// Everything except the image.
    static let listedFields = ["modified", "deleted", "body", "date", "stored"]

    static func fields(_ item: SyncItem) -> [String: Any] {
        // Seconds as a number keep the exact value, which Firestore's own time type would round.
        var fields: [String: Any] = ["modified": ["doubleValue": item.modified.timeIntervalSinceReferenceDate],
                                     "deleted": ["booleanValue": item.deleted]]
        if let body = item.body { fields["body"] = ["bytesValue": body.base64EncodedString()] }
        if let date = item.date { fields["date"] = ["doubleValue": date.timeIntervalSinceReferenceDate] }
        if let image = item.image { fields["image"] = ["bytesValue": image.base64EncodedString()] }
        return fields
    }

    static func item(_ document: [String: Any]) -> SyncItem? {
        guard let name = (document["name"] as? String)?.split(separator: "/").last.map(String.init),
              let modified = date(document, "modified") else { return nil }
        return SyncItem(name: name, modified: modified, deleted: value(document, "deleted", "booleanValue") as? Bool ?? false,
                        body: data(document, "body"), date: date(document, "date"),
                        stored: (value(document, "stored", "timestampValue") as? String).flatMap(time))
    }

    static func data(_ document: [String: Any], _ field: String) -> Data? {
        (value(document, field, "bytesValue") as? String).flatMap { Data(base64Encoded: $0) }
    }

    private static func date(_ document: [String: Any], _ field: String) -> Date? {
        (value(document, field, "doubleValue") as? NSNumber).map { Date(timeIntervalSinceReferenceDate: $0.doubleValue) }
    }

    private static func value(_ document: [String: Any], _ field: String, _ type: String) -> Any? {
        ((document["fields"] as? [String: Any])?[field] as? [String: Any])?[type]
    }

    static func text(of date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    /// Firestore writes up to 9 decimals and leaves them out for whole seconds; the system parser accepts only some of these.
    static func time(_ text: String) -> ServerTime? {
        let parts = text.dropLast(text.hasSuffix("Z") ? 1 : 0).split(separator: ".")
        guard text.hasSuffix("Z"), let whole = parts.first, parts.count <= 2,
              let date = try? Date("\(whole)Z", strategy: Date.ISO8601FormatStyle()) else { return nil }
        return ServerTime(text: text, date: date + (parts.count == 2 ? Double("0.\(parts[1])") ?? 0 : 0))
    }
}

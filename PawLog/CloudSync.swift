import AuthenticationServices
import Security
import SwiftUI

/// Keeps this phone and the other one up to date through Firebase. Both sign in with their own Google account and share one set of data.
@MainActor
final class CloudSync: ObservableObject {
    static let shared = CloudSync(store: Store(), config: FirebaseConfig())
    /// Push notifications need a paid developer account, so changes are fetched regularly while the app is open.
    static let interval: Duration = .seconds(15), retryInterval: Duration = .seconds(60)

    let store: Store
    /// False until GoogleService-Info.plist is added to the project. See the README.
    let isAvailable: Bool
    /// A sync or sign-in the user asked for is running.
    @Published private(set) var isBusy = false
    @Published private(set) var lastSync: Date?
    @Published private(set) var problem: String?
    @Published private(set) var email: String?
    private let server: FirebaseServer?
    private let clientID: String?
    private var loop: Task<Void, Never>?
    private var running: Task<Void, Error>?
    private var pendingUpload: Task<Void, Never>?

    var isOn: Bool { store.cloud != nil }
    var needsSignIn: Bool { email == nil }

    init(store: Store, config: FirebaseConfig?) {
        self.store = store
        isAvailable = config != nil
        clientID = config?.googleClientID
        let session = config == nil ? nil : SessionKeychain.read()
        server = config.map { FirebaseServer(config: $0, session: session, onSession: SessionKeychain.write) }
        email = session?.email
        store.onLocalChange = { [weak self] in self?.uploadSoon() }
    }

    /// Called when the app opens or comes back: syncs now and then regularly.
    func resume() {
        guard isAvailable, isOn, !needsSignIn, store.canSave, loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.exchange()
                try? await Task.sleep(for: self.problem == nil ? Self.interval : Self.retryInterval)
            }
        }
    }

    /// Called when the app leaves the screen. An exchange already running may still finish.
    func pause() {
        loop?.cancel()
        loop = nil
    }

    /// Signs in with Google. `browser` shows Google's page and returns the address it ends at.
    func signIn(browser: (URL, _ scheme: String) async throws -> URL) async {
        guard let server else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            guard let clientID else { throw FirebaseError.noGoogleClient }
            let google = GoogleSignIn(clientID: clientID)
            let callback = try await browser(google.url, google.scheme)
            guard let code = google.code(from: callback) else { throw FirebaseError.other("Google") }
            email = try await server.signIn(google, code: code)
        } catch ASWebAuthenticationSessionError.canceledLogin {
            return
        } catch { return problem = Self.describe(error) }
        problem = nil
        if !isOn { store.startCloud() }
        resume()
        await exchange()
    }

    /// Stops syncing and signs out but keeps the data on this phone.
    func turnOff() async {
        pause()
        pendingUpload?.cancel()
        running?.cancel()
        running = nil
        store.stopCloud()
        await server?.signOut()
        email = nil
        lastSync = nil
        problem = nil
    }

    func syncNow() async {
        guard isOn, !needsSignIn else { return }
        isBusy = true
        defer { isBusy = false }
        await exchange()
    }

    /// Waits a moment, so several changes in a row are sent together.
    private func uploadSoon() {
        guard isAvailable, !needsSignIn else { return }
        pendingUpload?.cancel()
        pendingUpload = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            // A running exchange may already have passed this change, so wait for it and start another.
            _ = await self?.running?.result
            await self?.exchange()
        }
    }

    /// Runs one exchange at a time; a second caller waits for the one already running.
    private func exchange() async {
        guard let server, isOn, !needsSignIn, store.canSave else { return }
        let task = running ?? Task { [store] in try await store.exchange(with: server) }
        let isMine = running == nil
        running = task
        let result = await task.result
        // Syncing may have been stopped meanwhile.
        guard isMine, running == task else { return }
        running = nil
        guard isOn else { return }
        switch result {
        case .success:
            lastSync = .now
            problem = nil
        case .failure(is CancellationError): break
        case .failure(let error):
            problem = Self.describe(error)
            if error as? FirebaseError == .signedOut {
                email = nil
                pause()
            }
        }
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case FirebaseError.tooManyAttempts: "試太多次了，請過幾分鐘再試。"
        case FirebaseError.signInDisabled: "Firebase 專案還沒開啟 Google 登入。"
        case FirebaseError.noGoogleClient: "設定檔裡沒有 Google 登入的資料。請在 Firebase 開啟 Google 登入後，重新下載 GoogleService-Info.plist。"
        case FirebaseError.signedOut: "登入已失效，請重新登入。這台手機的資料還在。"
        case FirebaseError.notAllowed: "這個帳號沒有權限。請檢查 Firestore 的安全規則裡有沒有這個 Gmail（要用小寫）。"
        case FirebaseError.noDatabase: "Firebase 專案裡還沒有建立 Firestore 資料庫。"
        case FirebaseError.quotaExceeded: "今天的免費額度用完了，明天會自動繼續。"
        case FirebaseError.other(let message): "同步失敗：\(message)"
        case let error as SyncItemError: error.message
        case is URLError: "目前連不上網路，連上後會自動同步。"
        default: "同步失敗：\(error.localizedDescription)"
        }
    }
}

/// Keeps the sign-in in the keychain.
enum SessionKeychain {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "PawLog.firebase", kSecAttrAccount as String: "session"]
    }

    static func read() -> FirebaseSession? {
        var query = query, result: CFTypeRef?
        query[kSecReturnData as String] = true
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(FirebaseSession.self, from: data)
    }

    @Sendable static func write(_ session: FirebaseSession?) {
        SecItemDelete(query as CFDictionary)
        guard let session, let data = try? JSONEncoder().encode(session) else { return }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}

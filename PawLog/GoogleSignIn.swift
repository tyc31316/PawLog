import CryptoKit
import Foundation

/// One sign-in with Google in the system's browser window, following OAuth 2.0 for installed apps with PKCE.
/// The app only receives a one-time code; the password stays between you and Google.
struct GoogleSignIn: Sendable {
    let clientID: String
    /// Proves to Google that the code is redeemed by the app that asked for it.
    let verifier: String
    /// Comes back unchanged, so an answer to another request is not accepted.
    let state: String

    init(clientID: String) {
        self.clientID = clientID
        verifier = Self.random()
        state = Self.random()
    }

    /// The client ID with its parts reversed, which Google requires for apps. Only this app's sign-in window receives it,
    /// so it doesn't need to be registered in Info.plist.
    var scheme: String { clientID.split(separator: ".").reversed().joined(separator: ".") }
    var redirect: String { "\(scheme):/oauth2redirect" }

    var url: URL {
        var parts = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        let challenge = Self.encode(Data(SHA256.hash(data: Data(verifier.utf8))))
        parts.queryItems = [("client_id", clientID), ("redirect_uri", redirect), ("response_type", "code"), ("scope", "openid email"),
                            ("code_challenge", challenge), ("code_challenge_method", "S256"), ("state", state),
                            ("prompt", "select_account")].map { URLQueryItem(name: $0.0, value: $0.1) }
        return parts.url!
    }

    /// The one-time code in the address Google returned to; nil if sign-in failed or the answer is not for this request.
    func code(from callback: URL) -> String? {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.first(where: { $0.name == "state" })?.value == state else { return nil }
        return items.first { $0.name == "code" }?.value
    }

    private static func random() -> String { encode(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }) }

    private static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
    }
}

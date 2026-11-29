import CryptoKit
import Foundation

/// Sign in with Google without Google's SDK: the standard OAuth flow for
/// installed apps (authorization code with PKCE) in the system's web
/// sign-in sheet. The result is an ID token that fini's server verifies.
///
/// It needs an OAuth client ID of type "iOS" from Google Cloud Console, set as
/// `FINI_GOOGLE_CLIENT_ID` in `project.yml`. The same ID goes into the
/// server's `GOOGLE_AUDIENCES`.
struct GoogleSignIn: Sendable {
    let clientID: String

    enum Failure: Error, Equatable {
        /// The reply wasn't for the request this app made.
        case stateMismatch
        /// Google reported a problem, or the person declined.
        case denied(String)
        case noCode
        case noIdentityToken
    }

    /// One sign-in attempt: where to send the person, and the secrets that
    /// prove the reply belongs to it.
    struct Attempt: Sendable {
        let url: URL
        let state: String
        let verifier: String
        let nonce: String
    }

    /// Google's iOS client IDs double as a private URL scheme when reversed:
    /// `123-abc.apps.googleusercontent.com` → `com.googleusercontent.apps.123-abc`.
    var callbackScheme: String {
        clientID.split(separator: ".").reversed().joined(separator: ".")
    }

    var redirectURI: String { "\(callbackScheme):/oauth2redirect" }

    func begin() -> Attempt {
        let state = Nonce.make()
        let verifier = Nonce.make() + Nonce.make()
        let nonce = Nonce.make()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncodedString()

        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "openid email profile"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce),
        ]
        return Attempt(url: components.url!, state: state, verifier: verifier, nonce: nonce)
    }

    /// Pulls the authorization code out of the URL Google sent the person back to.
    func code(from callback: URL, for attempt: Attempt) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }

        if let problem = value("error") { throw Failure.denied(problem) }
        guard value("state") == attempt.state else { throw Failure.stateMismatch }
        guard let code = value("code"), !code.isEmpty else { throw Failure.noCode }
        return code
    }

    private struct TokenReply: Decodable {
        let id_token: String?
    }

    /// Swaps the code for an ID token. Installed-app clients have no secret;
    /// the PKCE verifier is what proves this app started the flow.
    func identityToken(code: String, for attempt: Attempt, transport: any HTTPTransport) async throws -> String {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "code_verifier", value: attempt.verifier),
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
        ]
        request.httpBody = Data((form.percentEncodedQuery ?? "").utf8)

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch {
            throw APIError.unreachable
        }
        guard (200..<300).contains(response.statusCode),
              let token = try? JSONDecoder().decode(TokenReply.self, from: data).id_token, !token.isEmpty
        else { throw Failure.noIdentityToken }
        return token
    }
}

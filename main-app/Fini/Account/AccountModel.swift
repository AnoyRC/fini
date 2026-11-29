import CryptoKit
import Foundation
import Observation
import Security
#if canImport(UIKit)
import UIKit
#endif

/// Where this build finds fini's server and its sign-in providers.
struct AccountConfig: Sendable {
    /// Nil when the build has no server, which hides everything account-related.
    var baseURL: URL?
    /// The app's Google OAuth client ID. Nil hides the Google button.
    var googleClientID: String?
    /// Debug only: get identities from the local dev server instead of Apple and Google.
    var usesDevIdentities = false
    /// RevenueCat's public key for this build. Nil means there is nothing to buy.
    var revenueCatKey: String?
    /// fini's website, for the privacy policy and terms. Nil hides those links.
    var websiteURL: URL?

    var privacyURL: URL? { websiteURL?.appending(path: "privacy") }
    var termsURL: URL? { websiteURL?.appending(path: "terms") }

    /// Reads the values the build put into Info.plist (see `project.yml`).
    static func fromBundle() -> AccountConfig {
        let info = Bundle.main.infoDictionary ?? [:]
        func value(_ key: String) -> String? {
            guard let raw = info[key] as? String else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty ? nil : trimmed
        }
        var baseURL = value("FiniAPIBaseURL").flatMap { URL(string: $0) }
        if let override = LaunchOptions.apiOverride.flatMap({ URL(string: $0) }) {
            baseURL = override
        }
        return AccountConfig(
            baseURL: baseURL,
            googleClientID: value("FiniGoogleClientID"),
            usesDevIdentities: LaunchOptions.devSignIn,
            revenueCatKey: value("FiniRevenueCatKey"),
            websiteURL: value("FiniWebsiteURL").flatMap { URL(string: $0) }
        )
    }
}

/// One-time values that tie a sign-in request to the token that comes back.
enum Nonce {
    static func make() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max) }
        return Data(bytes).base64URLEncodedString()
    }

    static func sha256Hex(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// The optional fini account on this device.
///
/// fini is local-first: everything works signed out, and nothing here ever
/// blocks on the network. A saved session is restored instantly at launch,
/// a failed request leaves the person signed in, and only the server saying
/// the session is over signs them out. Signing out never touches local data.
@MainActor
@Observable
final class AccountModel {
    enum Provider: String, Sendable {
        case apple, google

        var title: String {
            switch self {
            case .apple: "Apple"
            case .google: "Google"
            }
        }
    }

    /// The signed-in account, or nil for a guest.
    private(set) var user: AccountUser?
    /// Set when the server ended this device's session, so the app can say so.
    var notice: String?

    let config: AccountConfig

    @ObservationIgnored private let store: any SessionStoring
    @ObservationIgnored private let client: APIClient?
    @ObservationIgnored private var refreshToken: String?
    @ObservationIgnored private var accessToken: (value: String, expires: Date)?
    @ObservationIgnored private var renewal: Task<String, Error>?
    @ObservationIgnored private var checkedAt: Date?
    @ObservationIgnored private let now: @Sendable () -> Date

    /// How long a confirmed session is trusted before the app asks again.
    static let checkInterval: TimeInterval = 24 * 60 * 60
    /// How often a plan that lapsed on a device that was syncing is looked at again.
    static let lapsedCheckInterval: TimeInterval = 15 * 60

    init(
        config: AccountConfig,
        store: any SessionStoring,
        transport: any HTTPTransport = URLSessionTransport(),
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.config = config
        self.store = store
        self.now = now
        self.client = config.baseURL.map { APIClient(baseURL: $0, transport: transport) }
        if client != nil, let saved = store.load() {
            user = saved.user
            refreshToken = saved.refreshToken
            checkedAt = saved.checkedAt
            if let token = saved.accessToken, let expires = saved.accessTokenExpiresAt {
                accessToken = (token, expires)
            }
        }
    }

    var isSignedIn: Bool { user != nil }

    /// False when this build has no server to talk to.
    var isAvailable: Bool { client != nil }

    var offersApple: Bool {
        guard isAvailable else { return false }
        if config.usesDevIdentities { return true }
        return Self.canSignInWithApple
    }

    /// Sign in with Apple needs the build to carry its entitlement. Every iOS
    /// build does. A Mac build only does when it is signed with the developer
    /// team; one signed to run locally doesn't, and Apple's sheet would fail.
    static let canSignInWithApple: Bool = {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(task, "com.apple.developer.applesignin" as CFString, nil)
        return value != nil
        #else
        return true
        #endif
    }()

    var offersGoogle: Bool {
        isAvailable && (config.usesDevIdentities || config.googleClientID != nil)
    }

    var offersSignIn: Bool { offersApple || offersGoogle }

    // MARK: Signing in and out

    private struct SignInBody: Encodable, Sendable {
        struct Device: Encodable, Sendable {
            let name: String
            let platform: String
        }
        let identityToken: String
        let nonce: String?
        let name: String?
        /// Apple's one-time code. The server swaps it for a token it uses
        /// only to revoke the sign-in if the account is deleted.
        let authorizationCode: String?
        let device: Device
    }

    private struct RefreshBody: Encodable, Sendable {
        let refreshToken: String
    }

    private struct MeReply: Decodable, Sendable {
        let user: AccountUser
    }

    /// Only the kind of device is sent, never its own name, which often
    /// contains the owner's.
    private static var device: SignInBody.Device {
        #if os(macOS)
        SignInBody.Device(name: "Mac", platform: "macos")
        #else
        UIDevice.current.userInterfaceIdiom == .pad
            ? SignInBody.Device(name: "iPad", platform: "ipados")
            : SignInBody.Device(name: "iPhone", platform: "ios")
        #endif
    }

    /// Trades an identity token from Apple or Google for a fini session.
    func completeSignIn(
        _ provider: Provider, identityToken: String, nonce: String?, name: String?, authorizationCode: String? = nil
    ) async throws {
        guard let client else { throw APIError.unavailable }
        let cleanName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let reply: SessionReply = try await client.post(
            "/v1/auth/\(provider.rawValue)",
            body: SignInBody(
                identityToken: identityToken,
                nonce: nonce,
                name: cleanName?.isEmpty == false ? cleanName : nil,
                authorizationCode: authorizationCode,
                device: Self.device
            )
        )
        adopt(reply)
        // Signing in is itself a fresh confirmation from the server.
        checkedAt = now()
        persist()
        notice = nil
    }

    #if DEBUG
    private struct DevTokenBody: Encodable, Sendable {
        let provider: String
        let nonce: String
    }

    private struct DevTokenReply: Decodable, Sendable {
        let identityToken: String
        let name: String
    }

    /// Signs in with a made-up identity from the local dev server
    /// (`npm run dev:fake`), then takes the same path as a real sign-in.
    func signInWithDevIdentity(_ provider: Provider) async throws {
        guard let client else { throw APIError.unavailable }
        let nonce = Nonce.make()
        let token: DevTokenReply = try await client.post(
            "/dev/identity-token", body: DevTokenBody(provider: provider.rawValue, nonce: nonce)
        )
        try await completeSignIn(provider, identityToken: token.identityToken, nonce: nonce, name: token.name)
    }
    #endif

    /// Signs this device out. It works offline: the device forgets its session
    /// first and tells the server if it can. Local data is left alone.
    func signOut() async {
        let token = refreshToken
        forgetSession()
        notice = nil
        if let client, let token {
            try? await client.post("/v1/auth/logout", body: RefreshBody(refreshToken: token))
        }
    }

    /// Deletes the account on the server. This needs a connection; if it
    /// fails the account and the session are left as they were.
    func deleteAccount() async throws {
        guard let client, isSignedIn else { throw APIError.unavailable }
        let token = try await validAccessToken()
        try await client.delete("/v1/me", token: token)
        forgetSession()
        notice = nil
    }

    /// Brings the profile and plan up to date when there's a connection.
    /// Called on launch and on returning to the app; safe to call any time.
    ///
    /// Unless forced, it asks the server at most once a day. A check may need
    /// a fresh access token, which swaps the refresh token; the server allows
    /// for a swap whose reply was lost, but there is no reason to swap often.
    func refresh(force: Bool = false) async {
        guard let client, isSignedIn else { return }
        if !force, let checkedAt, now().timeIntervalSince(checkedAt) < Self.checkInterval { return }
        do {
            let token = try await validAccessToken()
            let reply: MeReply = try await client.get("/v1/me", token: token)
            user = reply.user
            checkedAt = now()
            persist()
        } catch let error as APIError where error.endsSession {
            sessionEnded()
        } catch {
            // Offline, or the server is having trouble: stay signed in.
        }
    }

    /// For a device that was syncing when the plan lapsed: asks the server
    /// for the plan again, at most every 15 minutes, while it isn't Pro. The
    /// server answers this without calling the store, so it costs nothing.
    func refreshWhileLapsed() async {
        guard let user, user.plan != .pro else { return }
        if let checkedAt, now().timeIntervalSince(checkedAt) < Self.lapsedCheckInterval { return }
        await refresh(force: true)
    }

    private struct NoBody: Encodable, Sendable {}

    /// Asks fini's server to check this account's plan with the store for
    /// itself, and takes its answer. The app sends nothing but who it is, so
    /// it can't talk the server into a plan. Returns false if the server
    /// couldn't be asked or couldn't check; the plan is then left as it was.
    @discardableResult
    func verifyPlan() async -> Bool {
        guard let client, isSignedIn else { return false }
        do {
            let token = try await validAccessToken()
            let reply: MeReply = try await client.post("/v1/me/plan/refresh", body: NoBody(), token: token)
            user = reply.user
            checkedAt = now()
            persist()
            return true
        } catch let error as APIError where error.endsSession {
            sessionEnded()
            return false
        } catch {
            return false
        }
    }

    // MARK: For sync

    /// The server and a current access token, for fini Pro sync. The token
    /// comes through the same single renewal path as everything else here:
    /// refresh tokens work once, so a second path would spend one twice and
    /// the server would sign this device out.
    func authorizedClient() async throws -> (client: APIClient, token: String) {
        guard let client, isSignedIn else { throw APIError.unavailable }
        return (client, try await validAccessToken())
    }

    /// Called with an error from a request made with `authorizedClient()`.
    /// If the server says the session is over, this device signs out, as it
    /// would for any other request.
    func requestFailed(_ error: Error) {
        if let error = error as? APIError, error.endsSession {
            sessionEnded()
        }
    }

    // MARK: Session upkeep

    /// An access token good for at least the next minute, renewing it if
    /// needed. Concurrent callers share one renewal, because each refresh
    /// token works only once.
    private func validAccessToken() async throws -> String {
        if let accessToken, accessToken.expires.timeIntervalSince(now()) > 60 {
            return accessToken.value
        }
        if let renewal {
            return try await renewal.value
        }
        guard let client, let refreshToken else { throw APIError.unavailable }

        let task = Task { () throws -> String in
            let reply: SessionReply = try await client.post(
                "/v1/auth/refresh", body: RefreshBody(refreshToken: refreshToken)
            )
            self.adopt(reply)
            return reply.accessToken
        }
        renewal = task
        defer { renewal = nil }
        do {
            return try await task.value
        } catch let error as APIError where error.endsSession {
            sessionEnded()
            throw error
        }
    }

    private func adopt(_ reply: SessionReply) {
        user = reply.user
        refreshToken = reply.refreshToken
        accessToken = (reply.accessToken, now().addingTimeInterval(TimeInterval(reply.accessTokenExpiresIn)))
        persist()
    }

    private func persist() {
        guard let user, let refreshToken else { return }
        store.save(StoredSession(
            refreshToken: refreshToken,
            user: user,
            checkedAt: checkedAt,
            accessToken: accessToken?.value,
            accessTokenExpiresAt: accessToken?.expires
        ))
    }

    private func forgetSession() {
        user = nil
        refreshToken = nil
        accessToken = nil
        checkedAt = nil
        store.clear()
    }

    private func sessionEnded() {
        guard isSignedIn else { return }
        forgetSession()
        notice = "You were signed out on this device. Your data here is untouched. Sign in again to use your account."
    }
}

import Foundation
import Testing
@testable import Fini

/// Stands in for the network: answers each request from a script and keeps a
/// list of what was asked.
final class StubTransport: HTTPTransport, @unchecked Sendable {
    enum Answer {
        case reply(status: Int, json: String)
        case offline
    }

    private let lock = NSLock()
    private var answers: [String: Answer] = [:]
    private var log: [String] = []
    private var sent: [String: Data] = [:]

    /// The last body sent to a path, as JSON.
    func body(_ path: String) -> [String: Any]? {
        lock.withLock { sent[path] }.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// The paths requested so far, in order, as "METHOD /path".
    var requests: [String] { lock.withLock { log } }

    func set(_ path: String, _ answer: Answer) {
        lock.withLock { answers[path] = answer }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let path = request.url?.path ?? ""
        let answer = lock.withLock { () -> Answer? in
            log.append("\(request.httpMethod ?? "GET") \(path)")
            if let body = request.httpBody { sent[path] = body }
            return answers[path]
        }
        switch answer {
        case .reply(let status, let json):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (Data(json.utf8), response)
        case .offline, nil:
            throw URLError(.notConnectedToInternet)
        }
    }
}

let userJSON = #"{"id":"u1","displayName":"Ana","email":"ana@example.com","plan":"free","providers":["apple"]}"#

func sessionJSON(access: String = "access-1", refresh: String = "refresh-1", expiresIn: Int = 900) -> String {
    #"{"accessToken":"\#(access)","accessTokenExpiresIn":\#(expiresIn),"refreshToken":"\#(refresh)","user":\#(userJSON)}"#
}

let ana = AccountUser(id: "u1", displayName: "Ana", email: "ana@example.com", plan: .free, providers: ["apple"])
let accountTestConfig = AccountConfig(baseURL: URL(string: "https://api.fini.test")!, googleClientID: nil)

@MainActor
@Suite struct AccountModelTests {
    @Test func startsAsGuestAndOffersNothingWithoutAServer() {
        let account = AccountModel(config: AccountConfig(), store: MemorySessionStore(), transport: StubTransport())
        #expect(!account.isSignedIn)
        #expect(!account.isAvailable)
        #expect(!account.offersSignIn)
    }

    @Test func restoresASavedSessionWithoutTouchingTheNetwork() {
        let transport = StubTransport()
        let store = MemorySessionStore(StoredSession(refreshToken: "refresh-1", user: ana))
        let account = AccountModel(config: accountTestConfig, store: store, transport: transport)
        #expect(account.user == ana)
        #expect(transport.requests.isEmpty)
    }

    @Test func signingInSavesTheSession() async throws {
        let transport = StubTransport()
        transport.set("/v1/auth/apple", .reply(status: 200, json: sessionJSON()))
        let store = MemorySessionStore()
        let account = AccountModel(config: accountTestConfig, store: store, transport: transport)

        try await account.completeSignIn(.apple, identityToken: "token", nonce: "n", name: "Ana")

        #expect(account.user == ana)
        #expect(store.load()?.refreshToken == "refresh-1")
        #expect(store.load()?.user == ana)
        #expect(store.load()?.checkedAt != nil)
    }

    @Test func aRefusedSignInLeavesAGuest() async {
        let transport = StubTransport()
        transport.set("/v1/auth/apple", .reply(
            status: 401, json: #"{"error":{"code":"invalid_identity_token","message":"That sign-in could not be verified."}}"#
        ))
        let account = AccountModel(config: accountTestConfig, store: MemorySessionStore(), transport: transport)

        await #expect(throws: APIError.server(status: 401, code: "invalid_identity_token", message: "That sign-in could not be verified.")) {
            try await account.completeSignIn(.apple, identityToken: "bad", nonce: nil, name: nil)
        }
        #expect(!account.isSignedIn)
    }

    @Test func beingOfflineNeverSignsAnyoneOut() async {
        let transport = StubTransport()   // every request fails as if offline
        let store = MemorySessionStore(StoredSession(refreshToken: "refresh-1", user: ana))
        let account = AccountModel(config: accountTestConfig, store: store, transport: transport)

        await account.refresh()

        #expect(account.user == ana)
        #expect(account.notice == nil)
        #expect(store.load() != nil)
    }

    @Test func aServerErrorNeverSignsAnyoneOut() async {
        let transport = StubTransport()
        transport.set("/v1/auth/refresh", .reply(status: 503, json: #"{"error":{"code":"server_error","message":"down"}}"#))
        let store = MemorySessionStore(StoredSession(refreshToken: "refresh-1", user: ana))
        let account = AccountModel(config: accountTestConfig, store: store, transport: transport)

        await account.refresh()

        #expect(account.user == ana)
        #expect(store.load() != nil)
    }

    @Test func refreshRenewsTheSessionAndUpdatesTheProfile() async {
        let transport = StubTransport()
        transport.set("/v1/auth/refresh", .reply(status: 200, json: sessionJSON(access: "access-2", refresh: "refresh-2")))
        transport.set("/v1/me", .reply(
            status: 200,
            json: #"{"user":{"id":"u1","displayName":"Ana","email":"ana@example.com","plan":"pro","providers":["apple"]}}"#
        ))
        let store = MemorySessionStore(StoredSession(refreshToken: "refresh-1", user: ana))
        let account = AccountModel(config: accountTestConfig, store: store, transport: transport)

        await account.refresh()

        #expect(account.user?.plan == .pro)
        #expect(store.load()?.refreshToken == "refresh-2")
        #expect(store.load()?.user.plan == .pro)
        #expect(transport.requests == ["POST /v1/auth/refresh", "GET /v1/me"])

        // Checked a moment ago: coming back to the app doesn't ask again.
        await account.refresh()
        #expect(transport.requests == ["POST /v1/auth/refresh", "GET /v1/me"])

        // Asking on purpose does, and reuses the access token it already has.
        await account.refresh(force: true)
        #expect(transport.requests == ["POST /v1/auth/refresh", "GET /v1/me", "GET /v1/me"])
    }

    @Test func asksTheServerAtMostOnceADay() async {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let transport = StubTransport()
        transport.set("/v1/auth/refresh", .reply(status: 200, json: sessionJSON(access: "access-2", refresh: "refresh-2")))
        transport.set("/v1/me", .reply(status: 200, json: #"{"user":\#(userJSON)}"#))

        // Confirmed an hour ago: launching again leaves the refresh token alone.
        let recent = MemorySessionStore(
            StoredSession(refreshToken: "refresh-1", user: ana, checkedAt: start.addingTimeInterval(-3600))
        )
        let account = AccountModel(config: accountTestConfig, store: recent, transport: transport, now: { start })
        await account.refresh()
        #expect(transport.requests.isEmpty)
        #expect(recent.load()?.refreshToken == "refresh-1")

        // Confirmed more than a day ago: time to check again.
        let stale = MemorySessionStore(
            StoredSession(refreshToken: "refresh-1", user: ana, checkedAt: start.addingTimeInterval(-25 * 3600))
        )
        let later = AccountModel(config: accountTestConfig, store: stale, transport: transport, now: { start })
        await later.refresh()
        #expect(transport.requests == ["POST /v1/auth/refresh", "GET /v1/me"])
        #expect(stale.load()?.refreshToken == "refresh-2")
        #expect(stale.load()?.checkedAt == start)
    }

    @Test func keepsTheAccessTokenSoARelaunchDoesNotSwapTheRefreshToken() async throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let transport = StubTransport()
        transport.set("/v1/auth/apple", .reply(status: 200, json: sessionJSON(expiresIn: 3600)))
        transport.set("/v1/me", .reply(status: 200, json: #"{"user":\#(userJSON)}"#))
        let store = MemorySessionStore()
        let first = AccountModel(config: accountTestConfig, store: store, transport: transport, now: { start })
        try await first.completeSignIn(.apple, identityToken: "token", nonce: nil, name: nil)
        #expect(store.load()?.accessToken == "access-1")

        // Launched again half an hour later: the saved access token still works.
        let relaunched = AccountModel(
            config: accountTestConfig, store: store, transport: transport, now: { start.addingTimeInterval(1800) }
        )
        await relaunched.refresh(force: true)
        #expect(transport.requests == ["POST /v1/auth/apple", "GET /v1/me"])
        #expect(store.load()?.refreshToken == "refresh-1")
    }

    @Test func sendsApplesOneTimeCodeWithTheSignIn() async throws {
        let transport = StubTransport()
        transport.set("/v1/auth/apple", .reply(status: 200, json: sessionJSON()))
        let account = AccountModel(config: accountTestConfig, store: MemorySessionStore(), transport: transport)
        try await account.completeSignIn(.apple, identityToken: "token", nonce: "n", name: nil, authorizationCode: "c.123")
        #expect(transport.body("/v1/auth/apple")?["authorizationCode"] as? String == "c.123")
    }

    @Test func aLapsedPlanIsAskedAboutAtMostEveryFifteenMinutes() async {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let transport = StubTransport()
        transport.set("/v1/auth/refresh", .reply(status: 200, json: sessionJSON(access: "access-2", refresh: "refresh-2")))
        transport.set("/v1/me", .reply(status: 200, json: #"{"user":\#(userJSON)}"#))

        let recent = MemorySessionStore(
            StoredSession(refreshToken: "refresh-1", user: ana, checkedAt: start.addingTimeInterval(-5 * 60))
        )
        await AccountModel(config: accountTestConfig, store: recent, transport: transport, now: { start })
            .refreshWhileLapsed()
        #expect(transport.requests.isEmpty)

        var proUser = ana
        proUser.plan = .pro
        let pro = MemorySessionStore(
            StoredSession(refreshToken: "refresh-1", user: proUser, checkedAt: start.addingTimeInterval(-3600))
        )
        await AccountModel(config: accountTestConfig, store: pro, transport: transport, now: { start })
            .refreshWhileLapsed()
        #expect(transport.requests.isEmpty, "a Pro plan waits for the daily check")

        let due = MemorySessionStore(
            StoredSession(refreshToken: "refresh-1", user: ana, checkedAt: start.addingTimeInterval(-20 * 60))
        )
        await AccountModel(config: accountTestConfig, store: due, transport: transport, now: { start })
            .refreshWhileLapsed()
        #expect(transport.requests == ["POST /v1/auth/refresh", "GET /v1/me"])
    }

    @Test func aSessionSavedBeforeTheCheckDateExistedStillLoads() throws {
        let old = #"{"refreshToken":"refresh-1","user":\#(userJSON)}"#
        let session = try JSONDecoder().decode(StoredSession.self, from: Data(old.utf8))
        #expect(session.refreshToken == "refresh-1")
        #expect(session.checkedAt == nil)
    }

    @Test func aRejectedRefreshSignsTheDeviceOutAndSaysSo() async {
        let transport = StubTransport()
        transport.set("/v1/auth/refresh", .reply(
            status: 401, json: #"{"error":{"code":"invalid_refresh_token","message":"This device is signed out."}}"#
        ))
        let store = MemorySessionStore(StoredSession(refreshToken: "stale", user: ana))
        let account = AccountModel(config: accountTestConfig, store: store, transport: transport)

        await account.refresh()

        #expect(!account.isSignedIn)
        #expect(account.notice != nil)
        #expect(store.load() == nil)
    }

    @Test func signingOutWorksOffline() async {
        let transport = StubTransport()   // the logout call fails
        let store = MemorySessionStore(StoredSession(refreshToken: "refresh-1", user: ana))
        let account = AccountModel(config: accountTestConfig, store: store, transport: transport)

        await account.signOut()

        #expect(!account.isSignedIn)
        #expect(store.load() == nil)
        #expect(transport.requests == ["POST /v1/auth/logout"])
    }

    @Test func deletingTheAccountNeedsTheServerToAgree() async throws {
        let transport = StubTransport()
        transport.set("/v1/auth/refresh", .reply(status: 200, json: sessionJSON()))
        let store = MemorySessionStore(StoredSession(refreshToken: "refresh-0", user: ana))
        let account = AccountModel(config: accountTestConfig, store: store, transport: transport)

        // The delete request can't get through: nothing changes.
        await #expect(throws: APIError.unreachable) { try await account.deleteAccount() }
        #expect(account.isSignedIn)
        #expect(store.load() != nil)

        transport.set("/v1/me", .reply(status: 204, json: ""))
        try await account.deleteAccount()
        #expect(!account.isSignedIn)
        #expect(store.load() == nil)
    }

    @Test func anUnknownPlanReadsAsFree() throws {
        let json = #"{"id":"u1","displayName":"","email":null,"plan":"platinum","providers":[]}"#
        let user = try JSONDecoder().decode(AccountUser.self, from: Data(json.utf8))
        #expect(user.plan == .free)
    }
}

@Suite struct GoogleSignInTests {
    let google = GoogleSignIn(clientID: "1234-abcd.apps.googleusercontent.com")

    @Test func usesTheReversedClientIDAsItsCallback() {
        #expect(google.callbackScheme == "com.googleusercontent.apps.1234-abcd")
        #expect(google.redirectURI == "com.googleusercontent.apps.1234-abcd:/oauth2redirect")
    }

    @Test func buildsAnAuthorizationRequestWithPKCE() throws {
        let attempt = google.begin()
        let items = try #require(URLComponents(url: attempt.url, resolvingAgainstBaseURL: false)?.queryItems)
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }

        #expect(attempt.url.host == "accounts.google.com")
        #expect(value("client_id") == google.clientID)
        #expect(value("response_type") == "code")
        #expect(value("scope") == "openid email profile")
        #expect(value("code_challenge_method") == "S256")
        #expect(value("state") == attempt.state)
        #expect(value("nonce") == attempt.nonce)
        // The challenge is derived from the verifier, which never leaves the app here.
        #expect(value("code_challenge") != attempt.verifier)
        #expect(attempt.verifier.count >= 43)
        #expect(google.begin().state != attempt.state)
    }

    @Test func readsTheCodeOnlyFromAReplyToItsOwnRequest() throws {
        let attempt = google.begin()
        let good = URL(string: "\(google.redirectURI)?state=\(attempt.state)&code=abc123")!
        #expect(try google.code(from: good, for: attempt) == "abc123")

        let forged = URL(string: "\(google.redirectURI)?state=someone-else&code=abc123")!
        #expect(throws: GoogleSignIn.Failure.stateMismatch) { try google.code(from: forged, for: attempt) }

        let declined = URL(string: "\(google.redirectURI)?error=access_denied&state=\(attempt.state)")!
        #expect(throws: GoogleSignIn.Failure.denied("access_denied")) { try google.code(from: declined, for: attempt) }

        let empty = URL(string: "\(google.redirectURI)?state=\(attempt.state)")!
        #expect(throws: GoogleSignIn.Failure.noCode) { try google.code(from: empty, for: attempt) }
    }
}

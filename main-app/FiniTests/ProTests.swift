import Foundation
import Testing
@testable import Fini

/// Stands in for RevenueCat: records what it was asked and reports what it is told to.
@MainActor
private final class FakePurchases: PurchasesClient {
    var isAnonymous = true
    private(set) var calls: [String] = []
    var statusOnLogIn = ProStatus.none
    /// Set to make the next attempts to reach RevenueCat fail.
    var isOffline = false
    var restoreResult: Result<ProStatus, ProError> = .success(.none)
    private var continuation: AsyncStream<ProStatus>.Continuation?

    func logIn(_ userID: String) async throws -> ProStatus {
        calls.append("logIn \(userID)")
        if isOffline { throw ProError.offline }
        isAnonymous = false
        return statusOnLogIn
    }

    func logOut() async throws -> ProStatus {
        calls.append("logOut")
        isAnonymous = true
        return .none
    }

    func restore() async throws -> ProStatus {
        calls.append("restore")
        return try restoreResult.get()
    }

    func updates() -> AsyncStream<ProStatus> {
        AsyncStream { self.continuation = $0 }
    }

    func showManageSubscriptions() async throws {
        calls.append("manage")
    }

    /// RevenueCat reports a change.
    func report(_ status: ProStatus) {
        continuation?.yield(status)
    }
}

private let active = ProStatus(
    isActive: true, expires: Date(timeIntervalSince1970: 1_900_000_000), willRenew: true, productID: "monthly", isSandbox: true
)

private let proUserJSON = #"{"user":{"id":"u1","displayName":"Ana","email":"ana@example.com","plan":"pro","providers":["apple"]}}"#

/// Waits, briefly, for something that happens on a later turn of the main actor.
@MainActor
private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<200 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

@MainActor
@Suite struct ProModelTests {
    private func signedIn(_ transport: StubTransport) -> AccountModel {
        transport.set("/v1/auth/refresh", .reply(status: 200, json: sessionJSON()))
        return AccountModel(
            config: accountTestConfig,
            store: MemorySessionStore(StoredSession(refreshToken: "refresh-1", user: ana, checkedAt: .now)),
            transport: transport
        )
    }

    private func guest(_ transport: StubTransport) -> AccountModel {
        AccountModel(config: accountTestConfig, store: MemorySessionStore(), transport: transport)
    }

    @Test func withNoStoreThereIsNothingToBuy() {
        let pro = ProModel(client: nil, account: guest(StubTransport()))
        #expect(!pro.isAvailable)
        #expect(!pro.isPro)
        #expect(pro.entryPoint(signedIn: true) == nil)
    }

    @Test func aGuestSignsInBeforeSeeingThePlans() {
        let pro = ProModel(client: FakePurchases(), account: guest(StubTransport()))
        #expect(pro.isAvailable)
        #expect(pro.entryPoint(signedIn: false) == .signIn)
        #expect(pro.entryPoint(signedIn: true) == .paywall)
    }

    @Test func purchasesFollowTheAccount() async throws {
        let transport = StubTransport()
        transport.set("/v1/auth/apple", .reply(status: 200, json: sessionJSON()))
        let account = guest(transport)
        let purchases = FakePurchases()
        let pro = ProModel(client: purchases, account: account)

        // A guest: nothing to move.
        await pro.accountChanged()
        #expect(purchases.calls.isEmpty)

        // Signing in files purchases under the account.
        try await account.completeSignIn(.apple, identityToken: "token", nonce: nil, name: nil)
        await pro.accountChanged()
        #expect(purchases.calls == ["logIn u1"])

        // Told again with nothing changed: nothing happens.
        await pro.accountChanged()
        #expect(purchases.calls == ["logIn u1"])

        // Signing out takes this device off the account's plan.
        await account.signOut()
        await pro.accountChanged()
        #expect(purchases.calls == ["logIn u1", "logOut"])
        #expect(!pro.isPro)
    }

    @Test func aFailedLinkIsTriedAgainAndHoldsThePaywallBack() async {
        let purchases = FakePurchases()
        purchases.isOffline = true
        let pro = ProModel(client: purchases, account: signedIn(StubTransport()))

        // Offline when the account appears: not linked, so no paywall yet.
        await pro.accountChanged()
        #expect(await pro.isLinkedToAccount() == false)
        #expect(purchases.calls == ["logIn u1", "logIn u1"])

        // Back online: the next attempt links, and the paywall may open.
        purchases.isOffline = false
        purchases.statusOnLogIn = active
        #expect(await pro.isLinkedToAccount())
        #expect(pro.isPro)
        #expect(await pro.isLinkedToAccount())
        #expect(purchases.calls == ["logIn u1", "logIn u1", "logIn u1"], "once linked, it isn't asked again")
    }

    @Test func startingUnderASavedAccountDoesNotLogInAgain() async {
        let purchases = FakePurchases()
        purchases.isAnonymous = false
        let pro = ProModel(client: purchases, account: signedIn(StubTransport()), linkedUserID: "u1")
        await pro.accountChanged()
        #expect(purchases.calls.isEmpty)
    }

    @Test func aPurchaseIsShownAtOnceAndCheckedByTheServer() async {
        let transport = StubTransport()
        transport.set("/v1/me/plan/refresh", .reply(status: 200, json: proUserJSON))
        let account = signedIn(transport)
        let pro = ProModel(client: FakePurchases(), account: account, linkedUserID: "u1")
        #expect(!pro.isConfirmedByServer)

        pro.purchased(active)

        #expect(pro.isPro, "shown straight away")
        #expect(await eventually { pro.isConfirmedByServer }, "then confirmed by fini's server")
        #expect(transport.requests.filter { $0 == "POST /v1/me/plan/refresh" }.count == 1)
        #expect(account.user?.plan == .pro)
    }

    @Test func aServerThatCannotConfirmIsAskedOnceNotForever() async {
        let transport = StubTransport()
        transport.set("/v1/me/plan/refresh", .reply(
            status: 503, json: #"{"error":{"code":"billing_not_configured","message":"not yet"}}"#
        ))
        let account = signedIn(transport)
        let purchases = FakePurchases()
        let pro = ProModel(client: purchases, account: account, linkedUserID: "u1")
        pro.start()
        await Task.yield()

        let asked = { transport.requests.filter { $0 == "POST /v1/me/plan/refresh" }.count }
        purchases.report(active)
        #expect(await eventually { asked() == 1 })
        #expect(pro.isPro)
        #expect(!pro.isConfirmedByServer)
        #expect(account.isSignedIn, "a refusal to check is no reason to sign anyone out")

        // RevenueCat repeats itself, as it does on every launch.
        purchases.report(active)
        purchases.report(active)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(asked() == 1)
    }

    @Test func aLapseIsTakenToTheServerToo() async {
        let transport = StubTransport()
        transport.set("/v1/me/plan/refresh", .reply(status: 200, json: #"{"user":\#(userJSON)}"#))
        let proUser = AccountUser(id: "u1", displayName: "Ana", email: nil, plan: .pro, providers: ["apple"])
        transport.set("/v1/auth/refresh", .reply(status: 200, json: sessionJSON()))
        let account = AccountModel(
            config: accountTestConfig,
            store: MemorySessionStore(StoredSession(refreshToken: "refresh-1", user: proUser, checkedAt: .now)),
            transport: transport
        )
        let purchases = FakePurchases()
        let pro = ProModel(client: purchases, account: account, linkedUserID: "u1")
        pro.start()
        await Task.yield()
        #expect(pro.isConfirmedByServer)

        // RevenueCat says the subscription has ended.
        purchases.report(.none)
        #expect(await eventually { !pro.isConfirmedByServer })
        #expect(account.user?.plan == .free)
    }

    @Test func aGuestIsNeverProAndRevenueCatLetsGoOfTheLastAccount() async {
        // RevenueCat still holds the previous person's customer from an earlier launch.
        let purchases = FakePurchases()
        purchases.isAnonymous = false
        let pro = ProModel(client: purchases, account: guest(StubTransport()))
        pro.start()
        await Task.yield()

        purchases.report(active)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(!pro.isPro, "their plan is not this guest's")

        await pro.accountChanged()
        #expect(purchases.calls == ["logOut"])
        #expect(purchases.isAnonymous)
    }

    @Test func restoringSaysWhatHappened() async {
        let purchases = FakePurchases()
        purchases.isAnonymous = false
        let pro = ProModel(client: purchases, account: signedIn(StubTransport()), linkedUserID: "u1")

        purchases.restoreResult = .success(.none)
        await pro.restore()
        #expect(pro.notice?.contains("No fini Pro purchase") == true)
        #expect(!pro.isPro)

        purchases.restoreResult = .success(active)
        await pro.restore()
        #expect(pro.notice == "fini Pro is restored.")
        #expect(pro.isPro)

        purchases.restoreResult = .failure(.offline)
        await pro.restore()
        #expect(pro.notice?.contains("Couldn't reach the App Store") == true)
        #expect(pro.isPro, "a failed restore takes nothing away")
        #expect(!pro.isRestoring)
    }

    @Test func aSubscriberManagesTheirPlan() {
        let pro = ProModel(client: FakePurchases(), account: signedIn(StubTransport()), linkedUserID: "u1")
        pro.purchased(active)
        #if os(iOS)
        #expect(pro.entryPoint(signedIn: true) == .manage)
        #else
        #expect(pro.entryPoint(signedIn: true) == nil)
        #endif
    }
}

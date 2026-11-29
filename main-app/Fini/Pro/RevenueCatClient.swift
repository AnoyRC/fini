import Foundation
import RevenueCat

extension ProStatus {
    /// Reads the fini Pro entitlement out of RevenueCat's customer record.
    init(_ info: CustomerInfo) {
        let entitlement = info.entitlements[ProStatus.entitlementID]
        self.init(
            isActive: entitlement?.isActive == true,
            expires: entitlement?.expirationDate,
            willRenew: entitlement?.willRenew == true,
            productID: entitlement?.productIdentifier,
            isSandbox: entitlement?.isSandbox == true
        )
    }
}

/// RevenueCat itself, behind the small surface the app uses.
@MainActor
final class RevenueCatClient: PurchasesClient {
    /// Starts RevenueCat. Returns nil, and starts nothing, when the build has
    /// no RevenueCat key or is running unit tests.
    ///
    /// - Parameter appUserID: the signed-in fini account, so purchases are
    ///   filed under it from the first moment. Nil starts an anonymous customer.
    static func start(apiKey: String?, appUserID: String?) -> RevenueCatClient? {
        guard let apiKey, !LaunchOptions.isRunningTests else { return nil }
        Purchases.configure(with: Configuration.Builder(withAPIKey: apiKey).with(appUserID: appUserID))
        return RevenueCatClient()
    }

    private init() {}

    var isAnonymous: Bool { Purchases.shared.isAnonymous }

    func logIn(_ userID: String) async throws -> ProStatus {
        try await translating { ProStatus(try await Purchases.shared.logIn(userID).customerInfo) }
    }

    func logOut() async throws -> ProStatus {
        try await translating { ProStatus(try await Purchases.shared.logOut()) }
    }

    func restore() async throws -> ProStatus {
        try await translating { ProStatus(try await Purchases.shared.restorePurchases()) }
    }

    func updates() -> AsyncStream<ProStatus> {
        AsyncStream { continuation in
            let task = Task {
                for await info in Purchases.shared.customerInfoStream {
                    continuation.yield(ProStatus(info))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func showManageSubscriptions() async throws {
        try await translating { try await Purchases.shared.showManageSubscriptions() }
    }

    /// Turns RevenueCat's errors into the two kinds the app tells apart.
    private func translating<Value>(_ work: () async throws -> Value) async throws -> Value {
        do {
            return try await work()
        } catch let error as ErrorCode where error == .networkError || error == .offlineConnectionError {
            throw ProError.offline
        } catch {
            throw ProError.failed
        }
    }
}

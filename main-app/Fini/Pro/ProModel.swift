import Foundation
import Observation

/// Whether fini Pro is active for the current customer, as RevenueCat sees it.
struct ProStatus: Equatable, Sendable {
    /// The entitlement in RevenueCat that means Pro.
    static let entitlementID = "fini_pro"

    var isActive: Bool
    /// When the current paid period ends, if it has an end.
    var expires: Date?
    var willRenew: Bool
    var productID: String?
    /// Bought in a store's sandbox or RevenueCat's Test Store, not with real money.
    var isSandbox: Bool

    static let none = ProStatus(isActive: false, expires: nil, willRenew: false, productID: nil, isSandbox: false)
}

enum ProError: Error, Equatable {
    /// The store couldn't be reached.
    case offline
    case failed
}

/// What the app needs from RevenueCat. Tests swap in a stand-in.
@MainActor
protocol PurchasesClient: AnyObject {
    /// True while purchases belong to no fini account.
    var isAnonymous: Bool { get }
    func logIn(_ userID: String) async throws -> ProStatus
    func logOut() async throws -> ProStatus
    func restore() async throws -> ProStatus
    /// The status now, and again each time it changes.
    func updates() -> AsyncStream<ProStatus>
    /// Opens the store's own page for managing subscriptions.
    func showManageSubscriptions() async throws
}

/// fini Pro on this device.
///
/// Pro belongs to a fini account: RevenueCat is told which account is signed
/// in, and purchases are made under it. What RevenueCat reports is shown
/// straight away, and fini's server is asked to check it for itself, because
/// only the server's own check counts for anything the server provides.
@MainActor
@Observable
final class ProModel {
    private(set) var status: ProStatus = .none
    /// A line for Settings after a restore: what happened.
    var notice: String?
    private(set) var isRestoring = false

    @ObservationIgnored private let client: (any PurchasesClient)?
    @ObservationIgnored private let account: AccountModel
    @ObservationIgnored private var listening: Task<Void, Never>?
    /// The account RevenueCat currently has purchases filed under.
    @ObservationIgnored private var linkedUserID: String?
    /// The last disagreement taken to the server, so it is raised once, not on every update.
    @ObservationIgnored private var raised: String?

    /// - Parameter linkedUserID: the account RevenueCat was started with, if any.
    init(client: (any PurchasesClient)?, account: AccountModel, linkedUserID: String? = nil) {
        self.client = client
        self.account = account
        self.linkedUserID = linkedUserID
    }

    /// False when this build has no store to sell through.
    var isAvailable: Bool { client != nil }

    /// Pro belongs to an account, so nobody is Pro while signed out, whatever
    /// RevenueCat still remembers from the last person signed in here.
    var isPro: Bool { status.isActive && account.isSignedIn }

    /// True once fini's server has checked the subscription itself.
    var isConfirmedByServer: Bool { account.user?.plan == .pro }

    /// Starts following RevenueCat's reports. Safe to call more than once.
    func start() {
        guard let client, listening == nil else { return }
        listening = Task { [weak self] in
            for await status in client.updates() {
                self?.apply(status)
            }
        }
    }

    /// Keeps RevenueCat in step with who is signed in to fini. Call when that
    /// changes, and whenever the app comes forward: if an earlier attempt
    /// failed (no connection, say), this is what tries again.
    func accountChanged() async {
        await link()
    }

    /// Makes sure purchases will be filed under the signed-in account, which
    /// is what fini's server looks them up by. The paywall waits for this.
    /// Returns false if RevenueCat couldn't be told who is signed in.
    func isLinkedToAccount() async -> Bool {
        await link()
    }

    @discardableResult
    private func link() async -> Bool {
        guard let client else { return false }
        let userID = account.user?.id
        // In step already? When nobody is signed in that also needs RevenueCat
        // to have let go of whoever was (it remembers them between launches).
        if userID == linkedUserID, userID != nil || client.isAnonymous { return true }
        do {
            let status: ProStatus
            if let userID {
                status = try await client.logIn(userID)
            } else if !client.isAnonymous {
                // Signed out, or the account was deleted: stop showing its plan here.
                status = try await client.logOut()
            } else {
                status = .none
            }
            // Only now is it true; a failure above leaves it to be tried again.
            linkedUserID = userID
            raised = nil
            apply(status)
            return true
        } catch {
            // Nobody is signed in, so no plan should show, whatever RevenueCat still holds.
            if userID == nil { self.status = .none }
            return false
        }
    }

    /// A purchase or restore has just finished in the paywall.
    func purchased(_ status: ProStatus) {
        raised = nil
        apply(status)
    }

    func restore() async {
        guard let client, !isRestoring else { return }
        isRestoring = true
        defer { isRestoring = false }
        do {
            let restored = try await client.restore()
            raised = nil
            apply(restored)
            notice = restored.isActive ? "fini Pro is restored." : "No fini Pro purchase was found for this Apple Account."
        } catch ProError.offline {
            notice = "Couldn't reach the App Store. Check your connection and try again."
        } catch {
            notice = "Your purchases couldn't be restored. Try again in a moment."
        }
    }

    /// Opens the store's page for managing the subscription.
    func manage() async {
        do {
            try await client?.showManageSubscriptions()
        } catch {
            notice = "Couldn't open your subscriptions. You can manage them in the App Store."
        }
    }

    private func apply(_ status: ProStatus) {
        self.status = status
        reconcile()
    }

    /// When RevenueCat and fini's server disagree about the plan, asks the
    /// server to check again. Covers a purchase just made, and a renewal or
    /// cancellation the server hasn't heard about.
    private func reconcile() {
        guard let userID = account.user?.id, userID == linkedUserID else { return }
        guard status.isActive != isConfirmedByServer else { return }
        let disagreement = "\(userID)|\(status.isActive)"
        guard raised != disagreement else { return }
        raised = disagreement
        Task { await account.verifyPlan() }
    }
}

import FiniCore
import Foundation
import Observation
import OSLog

/// What sync needs to know about the fini account on this device.
@MainActor
protocol SyncAccount: AnyObject {
    /// The signed-in account, or nil for a guest.
    var syncUserID: String? { get }
    /// The server's own verdict that the account is Pro, as last heard.
    var syncIsPro: Bool { get }
    /// Asks the server to check the plan again.
    func recheckPlan() async
    /// Asks the server for the plan, at most every few minutes, while it
    /// isn't Pro. Costs the server nothing to answer.
    func recheckPlanIfLapsed() async
}

extension AccountModel: SyncAccount {
    var syncUserID: String? { user?.id }
    var syncIsPro: Bool { user?.plan == .pro }
    func recheckPlan() async { await verifyPlan() }
    func recheckPlanIfLapsed() async { await refreshWhileLapsed() }
}

/// fini Pro backup and sync: keeps this device's store in step with the
/// copy on fini's server.
///
/// A round reads every change since the last one, applies them in one go,
/// lets the recurring poster run, and then sends whatever this device changed.
/// When two copies of a row differ, a delete wins and is final; otherwise the
/// later stamp wins, and a tie goes to the server (`SyncMerge`).
///
/// Sync is on while someone is signed in and the server says they are Pro.
/// Being offline is never something the person has to deal with: the next
/// round simply tries again.
@MainActor
@Observable
final class SyncEngine {
    enum Status: Equatable {
        /// Signed out, not Pro, or this build has no server.
        case off
        /// Up to date as of `lastSyncedAt`, or not yet run.
        case idle
        case syncing
        /// The server couldn't be reached; the next round tries again.
        case unreachable
        /// The server says this account isn't Pro. Paused until the plan changes.
        case proRequired
        /// The account has seen a newer record format. Update fini on this device.
        case upgradeRequired
        /// The server turned a batch away. Retried later.
        case failed
        /// Both this device and the account hold data, so sync waits for the
        /// person to choose. Nothing runs by itself until they do.
        case needsChoice(Choice)
    }

    enum Choice: Equatable {
        /// This device has data and so does the account.
        case accountHasData
        /// This device's data was synced with a different account. If this
        /// account holds nothing, replacing leaves the device empty.
        case otherAccount(accountHasData: Bool)
    }

    private(set) var status: Status = .off
    private(set) var lastSyncedAt: Date?
    /// The account this store is bound to, if any.
    private(set) var boundUserID: String?
    /// The person chose "Not now" for the pending choice. It is offered
    /// again from Settings, and asked afresh if the account changes.
    private(set) var choiceDismissed = false

    /// Called just before "Replace" clears this device's data, so the app can
    /// close anything showing a row that is about to go.
    @ObservationIgnored var onWillReplace: (() -> Void)?

    @ObservationIgnored private let store: FiniStore
    @ObservationIgnored private let server: any SyncServer
    @ObservationIgnored private let bindings: any SyncBindingStoring
    @ObservationIgnored private let account: any SyncAccount
    /// Runs after records are applied: the poster and the reminders.
    @ObservationIgnored private let afterApply: @MainActor () -> Void
    /// Whether rounds start by themselves. Off under tests.
    @ObservationIgnored private let automatic: Bool
    /// False when the store couldn't be opened and the app runs on a
    /// temporary one: that must never be sent anywhere.
    @ObservationIgnored private let storeIsReal: Bool
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let log = Logger(subsystem: "app.fini.Fini", category: "sync")

    @ObservationIgnored private var running = false
    @ObservationIgnored private var runAgain = false
    @ObservationIgnored private var soon: Task<Void, Never>?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var retryNotBefore: Date?
    @ObservationIgnored private var askedForPlanCheck = false
    /// Who the pending choice is about.
    @ObservationIgnored private var choiceUserID: String?

    static let pageSize = 500
    static let batchCount = 500
    /// Below the server's 1 MB limit, with room for the envelope.
    static let batchBytes = 900_000
    static let localSaveDelay: Duration = .seconds(3)
    static let tickInterval: Duration = .seconds(60)
    static let retryAfterFailure: TimeInterval = 15 * 60

    init(
        store: FiniStore,
        server: any SyncServer,
        bindings: any SyncBindingStoring,
        account: any SyncAccount,
        automatic: Bool,
        storeIsReal: Bool = true,
        now: @escaping () -> Date = { .now },
        afterApply: @escaping @MainActor () -> Void = {}
    ) {
        self.store = store
        self.server = server
        self.bindings = bindings
        self.account = account
        self.automatic = automatic
        self.storeIsReal = storeIsReal
        self.now = now
        self.afterApply = afterApply
        lastSyncedAt = bindings.load()?.lastSyncedAt
        boundUserID = bindings.load()?.userID
        status = isOn ? .idle : .off
        if automatic {
            store.onLocalSave = { [weak self] in self?.localSaveHappened() }
        }
    }

    private func saveBinding(_ binding: SyncBinding) {
        bindings.save(binding)
        boundUserID = binding.userID
    }

    private func clearBinding() {
        bindings.clear()
        boundUserID = nil
    }

    /// Whether "Erase all data" reaches every device: this store is syncing
    /// with the signed-in account. Otherwise it only clears this device.
    var erasesEverywhere: Bool {
        isOn && boundUserID != nil && boundUserID == account.syncUserID
    }

    /// Signed in, Pro by the server's word, and a real store to sync.
    var isOn: Bool {
        storeIsReal && account.syncUserID != nil && account.syncIsPro
    }

    // MARK: - When rounds run

    /// The app came to the front: sync now, then about once a minute.
    func appBecameActive() {
        guard automatic else { return }
        if !isOn, let user = account.syncUserID, boundUserID == user {
            // This device was syncing and the plan has since lapsed. If the
            // person has subscribed again (on another device, or the App
            // Store renewed late), find out soon rather than at the daily
            // check. The account model keeps this to every few minutes.
            Task { await account.recheckPlanIfLapsed() }
        }
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.tickInterval)
                guard !Task.isCancelled else { return }
                await self?.syncNow(manual: false)
            }
        }
        Task { await syncNow(manual: false) }
    }

    func appWentToBackground() {
        ticker?.cancel()
        ticker = nil
        soon?.cancel()
        soon = nil
    }

    /// Something was saved on this device: send it a few seconds after the
    /// last save, so a burst of edits goes in one round.
    func localSaveHappened() {
        guard automatic, isOn else { return }
        soon?.cancel()
        soon = Task { [weak self] in
            try? await Task.sleep(for: Self.localSaveDelay)
            guard !Task.isCancelled else { return }
            await self?.syncNow(manual: false)
        }
    }

    /// The signed-in account or its plan changed.
    func accountChanged() {
        askedForPlanCheck = false
        if choiceUserID != account.syncUserID {
            choiceUserID = nil
            if case .needsChoice = status { status = .idle }
        }
        guard isOn else {
            status = .off
            return
        }
        switch status {
        case .off, .proRequired, .failed:
            status = .idle
            retryNotBefore = nil
        default:
            break
        }
        if automatic { Task { await syncNow(manual: false) } }
    }

    /// The account was deleted on the server. Everything here stays, and is
    /// ready to be sent again if the person makes or joins another account.
    func accountDeleted() {
        clearBinding()
        lastSyncedAt = nil
        choiceUserID = nil
        store.silencingLocalSaves { store.markAllUnsent() }
        status = .off
    }

    /// "Erase all data" or `-finiReset`: this store no longer matches any
    /// account's.
    func storeErased() {
        clearBinding()
        lastSyncedAt = nil
        choiceUserID = nil
        status = isOn ? .idle : .off
    }

    // MARK: - Rounds

    /// Runs a round now. Manual rounds ("Sync now") skip the wait after a
    /// failure and retry a paused state.
    func syncNow(manual: Bool = true) async {
        guard isOn else {
            status = .off
            return
        }
        if case .needsChoice = status, choiceUserID == account.syncUserID { return }
        if !manual {
            if let retryNotBefore, now() < retryNotBefore { return }
            if status == .proRequired || status == .upgradeRequired { return }
        }
        if running {
            runAgain = true
            return
        }
        running = true
        defer { running = false }
        repeat {
            runAgain = false
            await round()
        } while runAgain && isOn
    }

    /// Thrown when the account changed in the middle of a round. Nothing
    /// from that round may be applied.
    private struct AccountChanged: Error {}

    private func checkStillSyncing(_ user: String) throws {
        guard isOn, account.syncUserID == user else { throw AccountChanged() }
    }

    private func round() async {
        guard let user = account.syncUserID else { return }
        status = .syncing
        do {
            if let binding = bindings.load(), binding.userID == user {
                try await regularRound(user: user, binding: binding)
            } else {
                try await firstSync(user: user)
            }
        } catch {
            await handle(error)
        }
    }

    private func regularRound(user: String, binding: SyncBinding) async throws {
        var (incoming, cursor, epoch) = try await pullAll(after: binding.cursor, user: user)
        try checkStillSyncing(user)

        if let current = epoch, let known = binding.epoch, current != known {
            // The server deleted this account's copy (Pro ended a month
            // ago) and the person has subscribed again. Everything here is
            // sent again; whatever another device has already sent back is
            // read from the start and merged by the usual rule. If this
            // round fails, the next one does the same again.
            store.silencingLocalSaves { store.markAllUnsent() }
            (incoming, cursor, epoch) = try await pullAll(after: 0, user: user)
            try checkStillSyncing(user)
        }

        // From here to the save there is no await: the poster can't run
        // while rules have arrived and their entries haven't.
        store.silencingLocalSaves {
            takeByMergeRule(incoming)
        }
        saveBinding(SyncBinding(userID: user, cursor: cursor, lastSyncedAt: binding.lastSyncedAt, epoch: epoch ?? binding.epoch))
        store.silencingLocalSaves { afterApply() }

        try await pushUnsent(user: user)
        finished(user: user)
    }

    /// Applies records from the server, except where this device holds an
    /// unsent change that the merge rule says beats them.
    private func takeByMergeRule(_ incoming: [SyncChange]) {
        let rows = store.syncRows()
        var take: [SyncChange] = []
        var keptRules: [SyncChange] = []
        for change in incoming {
            if let local = rows.row(change.collection, change.id), !local.isSynced,
               SyncMerge.deviceWins(server: change.stamps, device: Self.stamps(of: local)) {
                if change.collection == .rule { keptRules.append(change) }
                continue
            }
            take.append(change)
        }
        store.applySynced(take)
        store.keepFurthestPostedThrough(keptRules)
        store.save()
    }

    private static func stamps(of row: any SyncedModel) -> SyncStamps {
        SyncStamps(updatedAt: SyncStamp.millis(row.updatedAt), deletedAt: row.deletedAt.map(SyncStamp.millis))
    }

    /// The first round for this device and this account. Timestamps can't
    /// decide this one: a blank device that picked a currency would otherwise
    /// beat the account's real setup.
    private func firstSync(user: String) async throws {
        let syncedWithAnother = bindings.load() != nil
        let (incoming, cursor, epoch) = try await pullAll(after: 0, user: user)
        try checkStillSyncing(user)

        let deviceHasData = store.hasUserData()
        let accountHasData = Self.hasUserData(incoming)

        if deviceHasData, syncedWithAnother {
            // Never send one account's data to another.
            ask(.otherAccount(accountHasData: accountHasData), user: user)
            return
        }
        if deviceHasData, accountHasData {
            ask(.accountHasData, user: user)
            return
        }

        store.silencingLocalSaves {
            if deviceHasData {
                // Someone used fini as a guest, then bought Pro.
                store.prepareToKeepThisDevice(over: incoming)
            } else {
                // A new device: take the account's, whatever the stamps say.
                // Whatever the account lacks is then sent.
                store.markAllUnsent()
                store.applySynced(incoming)
            }
        }
        // Bound before anything is sent: if the send fails, the next round
        // is a normal one and sends the rest, rather than asking again.
        saveBinding(SyncBinding(userID: user, cursor: cursor, lastSyncedAt: nil, epoch: epoch))
        store.silencingLocalSaves { afterApply() }

        try await pushUnsent(user: user)
        finished(user: user)
    }

    /// "Replace what's on this device with your fini account."
    func replaceThisDevice() async {
        guard case .needsChoice = status, isOn, let user = account.syncUserID, !running else { return }
        running = true
        defer { running = false }
        status = .syncing
        do {
            let (incoming, cursor, epoch) = try await pullAll(after: 0, user: user)
            try checkStillSyncing(user)
            choiceUserID = nil
            onWillReplace?()
            store.silencingLocalSaves {
                store.removeUserDataForReplace()
                store.markAllUnsent()
                store.applySynced(incoming)
            }
            saveBinding(SyncBinding(userID: user, cursor: cursor, lastSyncedAt: nil, epoch: epoch))
            store.silencingLocalSaves { afterApply() }
            try await pushUnsent(user: user)
            finished(user: user)
        } catch {
            await handle(error)
        }
    }

    private func ask(_ choice: Choice, user: String) {
        if status != .needsChoice(choice) || choiceUserID != user { choiceDismissed = false }
        choiceUserID = user
        status = .needsChoice(choice)
    }

    /// "Not now": sync stays off on this device until the person chooses.
    func dismissChoice() {
        choiceDismissed = true
    }

    /// "Erase all data" while syncing: deletes every entry, rule, card,
    /// person and trip on every device, and resets the setup, by sending
    /// those changes. The profile itself is reset rather than deleted,
    /// because a delete is final.
    func eraseEverywhere(today: DayKey) async {
        guard erasesEverywhere else { return }
        store.silencingLocalSaves { store.eraseThroughSync(today: today) }
        await syncNow()
    }

    /// Whether an account's records hold anything a person made.
    private static func hasUserData(_ changes: [SyncChange]) -> Bool {
        changes.contains { change in
            switch change.data {
            case .entry, .rule, .card, .persona, .trip: true
            case .profile(let doc): doc.onboardingDone
            case .category, .cleared: false
            }
        }
    }

    /// Every page since `after`, held in memory. Nothing is applied until
    /// all of it is here. A record changed while paging can come twice; only
    /// its latest copy is kept.
    private func pullAll(after start: Int64, user: String) async throws -> ([SyncChange], Int64, Int?) {
        var all: [SyncChange] = []
        var cursor = start
        var epoch: Int?
        var more = true
        while more {
            let page = try await server.pull(after: cursor, limit: Self.pageSize)
            try checkStillSyncing(user)
            all += page.changes
            cursor = page.cursor
            epoch = page.epoch ?? epoch
            more = page.more && !page.changes.isEmpty
        }
        var seen = Set<String>()
        let latest = all.reversed().filter { seen.insert("\($0.collection.rawValue)/\($0.id)").inserted }
        return (latest.reversed(), cursor, epoch)
    }

    /// Sends every unsent row in batches. For each batch, the server's
    /// copies that won are applied first, by the merge rule, so a row edited
    /// while its send was in the air keeps its newer change. Only then are
    /// the rest marked as sent.
    private func pushUnsent(user: String) async throws {
        for batch in Self.batches(store.unsentChanges()) {
            let conflicts = try await server.push(batch)
            try checkStillSyncing(user)
            let lost = Set(conflicts.map { "\($0.collection.rawValue)/\($0.id)" })
            store.silencingLocalSaves {
                takeByMergeRule(conflicts)
                store.markSynced(batch.filter { !lost.contains("\($0.collection.rawValue)/\($0.id)") })
            }
        }
    }

    static func batches(_ changes: [SyncChange]) -> [[SyncChange]] {
        let encoder = JSONEncoder()
        var result: [[SyncChange]] = []
        var current: [SyncChange] = []
        var bytes = 0
        for change in changes {
            let size = (try? encoder.encode(change).count) ?? 1_000
            if !current.isEmpty, current.count >= batchCount || bytes + size > batchBytes {
                result.append(current)
                current = []
                bytes = 0
            }
            current.append(change)
            bytes += size + 1
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private func finished(user: String) {
        let when = now()
        lastSyncedAt = when
        if var binding = bindings.load(), binding.userID == user {
            binding.lastSyncedAt = when
            saveBinding(binding)
        }
        retryNotBefore = nil
        status = .idle
    }

    private func handle(_ error: Error) async {
        if error is AccountChanged {
            status = isOn ? .idle : .off
            return
        }
        guard let error = error as? APIError else {
            log.error("Sync round failed: \(error.localizedDescription)")
            status = .failed
            retryNotBefore = now().addingTimeInterval(Self.retryAfterFailure)
            return
        }
        switch error {
        case .unreachable:
            status = .unreachable
        case .unavailable:
            status = .off
        case .server(403, "pro_required", _):
            status = .proRequired
            // The plan this device knows may be out of date. Ask once.
            if !askedForPlanCheck {
                askedForPlanCheck = true
                await account.recheckPlan()
            }
        case .server(409, "upgrade_required", _):
            status = .upgradeRequired
        case .server(429, _, _):
            status = .unreachable
        case .server(401, _, _):
            // AccountModel has already signed this device out if it had to.
            status = isOn ? .unreachable : .off
        case .server(let code, _, let message):
            log.error("Sync refused (\(code)): \(message)")
            status = .failed
            retryNotBefore = now().addingTimeInterval(Self.retryAfterFailure)
        case .invalidResponse:
            log.error("Sync got an answer it couldn't read")
            status = .failed
            retryNotBefore = now().addingTimeInterval(Self.retryAfterFailure)
        }
    }
}

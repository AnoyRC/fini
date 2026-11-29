import FiniCore
import Foundation
import SwiftData
import Testing
@testable import Fini

private func rs(_ rupees: Int) -> Int { rupees * 100 }

// MARK: - Stand-ins

/// fini's server, in memory, for one account. It follows the real one: the
/// same merge rule, no conflict for identical copies, one entry per record at
/// its latest number, and stamps from the future pulled back.
@MainActor
final class MemorySyncServer: SyncServer {
    private(set) var records: [String: (seq: Int64, change: SyncChange)] = [:]
    private(set) var seq: Int64 = 0
    private(set) var pulls = 0
    private(set) var pushes = 0
    private(set) var epoch = 1

    var offline = false
    var failPushes = false
    var proRequired = false
    /// Stores the next push, then loses the reply.
    var loseNextPushReply = false
    /// Runs once, at the start of the next pull or push.
    var onNextPull: (() async -> Void)?
    var onNextPush: (() async -> Void)?

    private func key(_ change: SyncChange) -> String { "\(change.collection.rawValue)/\(change.id)" }

    func pull(after: Int64, limit: Int) async throws -> SyncPage {
        if let hook = onNextPull {
            onNextPull = nil
            await hook()
        }
        pulls += 1
        try check()
        let newer = records.values.filter { $0.seq > after }.sorted { $0.seq < $1.seq }
        let page = Array(newer.prefix(limit))
        return SyncPage(
            changes: page.map(\.change), cursor: page.last?.seq ?? after, more: newer.count > limit, epoch: epoch
        )
    }

    func push(_ changes: [SyncChange]) async throws -> [SyncChange] {
        if let hook = onNextPush {
            onNextPush = nil
            await hook()
        }
        pushes += 1
        try check()
        if failPushes { throw APIError.unreachable }
        let limit = SyncStamp.millis(.now) + 5 * 60 * 1000
        var conflicts: [SyncChange] = []
        for var change in changes {
            change.updatedAt = min(change.updatedAt, limit)
            change.deletedAt = change.deletedAt.map { min($0, limit) }
            let existing = records[key(change)]?.change
            if SyncMerge.deviceWins(server: existing?.stamps, device: change.stamps) {
                seq += 1
                records[key(change)] = (seq, change)
            } else if let existing, existing != change {
                conflicts.append(existing)
            }
        }
        if loseNextPushReply {
            loseNextPushReply = false
            throw APIError.unreachable
        }
        return conflicts
    }

    private func check() throws {
        if offline { throw APIError.unreachable }
        if proRequired { throw APIError.server(status: 403, code: "pro_required", message: "Sync is part of fini Pro.") }
    }

    func record(_ id: UUID) -> SyncChange? {
        records.values.first { $0.change.id == id }?.change
    }

    /// What the retention job does a month after Pro ends: every record goes,
    /// the counter carries on, and the epoch goes up.
    func wipe() {
        records.removeAll()
        epoch += 1
    }

    /// What the retention job does to an entry deleted a month ago: its
    /// stamps and number stay, what it said goes.
    func clearDeleted(_ id: UUID) {
        guard let (at, found) = records.first(where: { $0.value.change.id == id }), found.change.deletedAt != nil else {
            return
        }
        var change = found.change
        change.data = .cleared(change.collection)
        records[at] = (found.seq, change)
    }
}

/// Sends each request to the server of whichever account is signed in, as
/// the real server does by the access token.
@MainActor
final class AccountRoutedServer: SyncServer {
    let account: FakeAccount
    var servers: [String: MemorySyncServer] = [:]

    init(account: FakeAccount) {
        self.account = account
    }

    func server(for user: String) -> MemorySyncServer {
        if let found = servers[user] { return found }
        let made = MemorySyncServer()
        servers[user] = made
        return made
    }

    func pull(after: Int64, limit: Int) async throws -> SyncPage {
        try await server(for: account.syncUserID ?? "-").pull(after: after, limit: limit)
    }

    func push(_ changes: [SyncChange]) async throws -> [SyncChange] {
        try await server(for: account.syncUserID ?? "-").push(changes)
    }
}

@MainActor
final class FakeAccount: SyncAccount {
    var syncUserID: String?
    var syncIsPro: Bool
    private(set) var planChecks = 0

    init(user: String? = "ana", pro: Bool = true) {
        syncUserID = user
        syncIsPro = pro
    }

    func recheckPlan() async { planChecks += 1 }
    private(set) var lapsedChecks = 0
    func recheckPlanIfLapsed() async { lapsedChecks += 1 }
}

/// One device: its own store and engine, against a shared server.
@MainActor
final class Device {
    let bed: TestBed
    let bindings = MemorySyncBindingStore()
    var engine: SyncEngine!
    var today = DayKey(20_261_205)

    var store: FiniStore { bed.store }

    init(server: any SyncServer, account: any SyncAccount, blank: Bool = true) throws {
        bed = try blank ? freshDevice() : TestBed()
        engine = SyncEngine(
            store: bed.store, server: server, bindings: bindings, account: account, automatic: false,
            afterApply: { [weak self] in
                guard let self else { return }
                RecurringPoster(store: store).run(today: today)
            }
        )
    }

    func sync() async { await engine.syncNow() }

    /// What the app does on coming forward: post what has come due.
    func dayTick(_ day: DayKey) {
        today = day
        RecurringPoster(store: store).run(today: day)
    }
}

/// No two live entries may share an occurrence: that would count a bill twice.
@MainActor
private func expectNoDoubledOccurrences(_ store: FiniStore, sourceLocation: SourceLocation = #_sourceLocation) {
    let keys = store.liveEntries().compactMap(\.occurrenceKey)
    #expect(keys.count == Set(keys).count, "an occurrence was posted twice", sourceLocation: sourceLocation)
}

// MARK: - Tests

@MainActor
@Suite struct SyncEngineTests {
    let jan10 = DayKey(20_270_110)

    /// A device with real data that has made the account its own, and a
    /// second, blank device that has taken it.
    private func twoDevices() async throws -> (MemorySyncServer, FakeAccount, Device, Device, Filled) {
        let server = MemorySyncServer()
        let account = FakeAccount()
        let a = try Device(server: server, account: account)
        let filled = Filled(a.store)
        await a.sync()
        #expect(a.engine.status == .idle)
        let b = try Device(server: server, account: account)
        await b.sync()
        #expect(b.engine.status == .idle)
        expectSameMoney(a.store, b.store, "after B's first sync")
        return (server, account, a, b, filled)
    }

    /// Lets the clock move on, so the next stamp is later than the last.
    private func tick() { Thread.sleep(forTimeInterval: 0.003) }

    @Test func editsToDifferentRowsMeet() async throws {
        let (_, _, a, b, filled) = try await twoDevices()
        let lunch = try #require(a.store.liveEntries().first { $0.title == "Lunch" })
        var draft = a.store.draft(from: lunch)
        draft.amountMinor = rs(520)
        a.store.updateEntry(lunch, with: draft)
        let bAnu = try #require(b.store.livePersonas().first { $0.id == filled.anu.id })
        b.store.updatePersona(bAnu) { $0.name = "Anu M" }
        b.store.addEntry(EntryDraft(amountMinor: rs(75), day: DayKey(20_261_205), title: "Chai"))

        await a.sync()
        await b.sync()
        await a.sync()
        expectSameMoney(a.store, b.store, "after edits on both")
        #expect(a.store.livePersonas().first { $0.id == filled.anu.id }?.name == "Anu M")
        #expect(b.store.liveEntries().first { $0.id == lunch.id }?.amountMinor == rs(520))
        #expect(a.store.liveEntries().contains { $0.title == "Chai" })
        #expect(a.store.unsentChanges().isEmpty && b.store.unsentChanges().isEmpty)
    }

    @Test func whenBothEditOneRowTheLaterEditWins() async throws {
        let (_, _, a, b, filled) = try await twoDevices()
        a.store.updatePersona(filled.anu) { $0.name = "From A" }
        tick()
        let bAnu = try #require(b.store.livePersonas().first { $0.id == filled.anu.id })
        b.store.updatePersona(bAnu) { $0.name = "From B" }

        // B, with the later edit, reaches the server first; A's older edit loses.
        await b.sync()
        await a.sync()
        #expect(filled.anu.name == "From B")
        #expect(bAnu.name == "From B")
        #expect(a.store.unsentChanges().isEmpty)

        // And the other way round: the later edit arrives second and still wins.
        b.store.updatePersona(bAnu) { $0.emoji = "🅱️" }
        tick()
        a.store.updatePersona(filled.anu) { $0.emoji = "🅰️" }
        await b.sync()
        await a.sync()
        await b.sync()
        #expect(filled.anu.emoji == "🅰️")
        #expect(bAnu.emoji == "🅰️")
    }

    @Test func aDeleteBeatsALaterEdit() async throws {
        let (_, _, a, b, filled) = try await twoDevices()
        a.store.deleteCard(filled.card)
        tick()
        let bCard = try #require(b.store.liveCards().first { $0.id == filled.card.id })
        b.store.updateCard(bCard) { $0.name = "Renamed" }

        await b.sync()
        await a.sync()
        await b.sync()
        #expect(!bCard.isLive)
        #expect(!filled.card.isLive)
        expectSameMoney(a.store, b.store, "after a delete and an edit")
    }

    @Test func bothDevicesPostingTheSameOccurrenceMakeOneEntry() async throws {
        let (_, _, a, b, _) = try await twoDevices()
        a.dayTick(jan10)
        b.dayTick(jan10)
        await a.sync()
        await b.sync()
        await a.sync()
        expectNoDoubledOccurrences(a.store)
        expectNoDoubledOccurrences(b.store)
        #expect(Set(a.store.liveEntries().map(\.id)) == Set(b.store.liveEntries().map(\.id)))
        expectSameMoney(a.store, b.store, "after both posted January")
    }

    @Test func aConfirmedFigureSurvivesAStaleDevicePostingTheEstimateAgain() async throws {
        let (_, _, a, b, _) = try await twoDevices()
        a.dayTick(jan10)
        let estimate = try #require(a.store.entriesToConfirm(through: jan10).first { $0.dayKey == 20_270_101 })
        a.store.confirm(estimate, amountMinor: rs(84_100))
        await a.sync()

        // B hasn't heard; it posts January's salary as a guess, then syncs.
        b.dayTick(jan10)
        let bGuess = try #require(b.store.liveEntries().first { $0.id == estimate.id })
        #expect(bGuess.isEstimate)
        await b.sync()
        #expect(bGuess.amountMinor == rs(84_100))
        #expect(!bGuess.isEstimate)
        await a.sync()
        #expect(estimate.amountMinor == rs(84_100))
        expectNoDoubledOccurrences(b.store)
        expectSameMoney(a.store, b.store, "after a stale post")
    }

    @Test func aDeviceThatWasOfflineCatchesUp() async throws {
        let (server, _, a, b, filled) = try await twoDevices()
        server.offline = true
        b.store.addEntry(EntryDraft(amountMinor: rs(300), day: DayKey(20_261_204), title: "Offline lunch"))
        let bAnu = try #require(b.store.livePersonas().first { $0.id == filled.anu.id })
        b.store.settle(with: bAnu, amountMinor: rs(100), direction: .outflow, day: DayKey(20_261_204))
        await b.sync()
        #expect(b.engine.status == .unreachable)
        a.store.addPersona(name: "Dee")

        server.offline = false
        await a.sync()
        await b.sync()
        await a.sync()
        #expect(b.engine.status == .idle)
        expectSameMoney(a.store, b.store, "after coming back online")
        #expect(b.store.livePersonas().contains { $0.name == "Dee" })
    }

    // MARK: First sync

    @Test func aBlankDeviceTakesTheAccount() async throws {
        let (_, _, a, b, _) = try await twoDevices()
        let profile = try #require(b.store.existingProfile())
        #expect(profile.onboardingDone, "the new device leaves setup by itself")
        #expect(profile.currencyCode == "INR")
        #expect(b.store.fetch(FetchDescriptor<SpendCategory>()).count == DefaultCategories.all.count)
        #expect(b.bindings.load()?.userID == "ana")
        #expect(a.store.unsentChanges().isEmpty && b.store.unsentChanges().isEmpty)
    }

    /// Above all: a blank device that syncs first must not damage a real
    /// profile that arrives second.
    @Test func aBlankDeviceThatSyncedFirstDoesNotSpoilARealSetup() async throws {
        let server = MemorySyncServer()
        let account = FakeAccount()
        let blank = try Device(server: server, account: account)
        let blankProfile = try #require(blank.store.existingProfile())
        blank.store.updateProfile(blankProfile) { $0.currencyCode = "USD" } // picked, then gave up on setup
        await blank.sync()
        #expect(server.record(DerivedID.profile) != nil)

        tick()
        let real = try Device(server: server, account: account)
        _ = Filled(real.store)
        // The real setup was made before the blank device's currency pick.
        let realProfile = try #require(real.store.existingProfile())
        realProfile.updatedAt = SyncStamp.date(1_000)
        await real.sync()
        #expect(real.engine.status == .idle, "an account with no real data is not a reason to ask")
        #expect(realProfile.currencyCode == "INR")
        #expect(realProfile.onboardingDone)

        await blank.sync()
        #expect(blankProfile.currencyCode == "INR")
        #expect(blankProfile.onboardingDone)
        expectSameMoney(real.store, blank.store, "the blank device took the real setup")
    }

    @Test func whenBothHoldDataItAsksAndChangesNothing() async throws {
        let (server, account, a, _, _) = try await twoDevices()
        let c = try Device(server: server, account: account)
        c.store.addEntry(EntryDraft(amountMinor: rs(999), day: DayKey(20_261_201), title: "Only on C"))
        let before = server.seq

        await c.sync()
        #expect(c.engine.status == .needsChoice(.accountHasData))
        #expect(server.seq == before, "nothing was sent")
        #expect(c.store.liveEntries().map(\.title) == ["Only on C"], "nothing was applied")
        #expect(c.bindings.load() == nil)

        // Nothing runs by itself while the choice waits.
        let pulls = server.pulls
        await c.engine.syncNow(manual: false)
        await c.engine.syncNow()
        #expect(server.pulls == pulls)

        await c.engine.replaceThisDevice()
        #expect(c.engine.status == .idle)
        #expect(!c.store.liveEntries().contains { $0.title == "Only on C" })
        expectSameMoney(a.store, c.store, "after replacing C's data")
        #expect(server.seq == before, "C sent nothing of its own")
    }

    @Test func dataSyncedWithAnotherAccountIsNeverSentToThisOne() async throws {
        let account = FakeAccount(user: "ana")
        let server = AccountRoutedServer(account: account)
        let device = try Device(server: server, account: account)
        _ = Filled(device.store)
        await device.sync()
        #expect(device.engine.status == .idle)

        account.syncUserID = "ben"
        device.engine.accountChanged()
        await device.sync()
        #expect(device.engine.status == .needsChoice(.otherAccount(accountHasData: false)))
        #expect(server.server(for: "ben").records.isEmpty, "nothing reached Ben's account")
    }

    @Test func aFailedFirstSendIsFinishedNextRoundWithoutAsking() async throws {
        let server = MemorySyncServer()
        let account = FakeAccount()
        let a = try Device(server: server, account: account)
        _ = Filled(a.store)
        server.failPushes = true
        await a.sync()
        #expect(a.engine.status == .unreachable)
        #expect(a.bindings.load() != nil, "bound before the send")

        server.failPushes = false
        await a.sync()
        #expect(a.engine.status == .idle, "a normal round, not a question")
        #expect(a.store.unsentChanges().isEmpty)
        #expect(server.records.count == a.store.allChanges().count)
    }

    // MARK: Sending

    @Test func aFailedSendIsRetriedOnce() async throws {
        let (server, _, a, _, _) = try await twoDevices()
        a.store.addPersona(name: "Eve")
        server.failPushes = true
        await a.sync()
        #expect(a.store.unsentChanges().count == 1)
        server.failPushes = false
        let before = server.seq
        await a.sync()
        #expect(server.seq == before + 1, "sent once")
        #expect(a.store.unsentChanges().isEmpty)
    }

    @Test func aRowEditedWhileItsSendIsInTheAirIsSentAgain() async throws {
        let (server, _, a, b, filled) = try await twoDevices()
        a.store.updatePersona(filled.anu) { $0.name = "First" }
        server.onNextPush = {
            a.store.updatePersona(filled.anu) { $0.name = "Second" }
        }
        await a.sync()
        #expect(!filled.anu.isSynced, "the newer edit still has to go")
        await a.sync()
        await b.sync()
        #expect(b.store.livePersonas().first { $0.id == filled.anu.id }?.name == "Second")
    }

    @Test func aLostReplyStillEndsInStep() async throws {
        let (server, _, a, _, _) = try await twoDevices()
        a.store.addPersona(name: "Fay")
        server.loseNextPushReply = true
        await a.sync()
        #expect(a.store.unsentChanges().count == 1)
        let before = server.seq
        await a.sync()
        #expect(a.store.unsentChanges().isEmpty, "the server's copy came back and matched")
        #expect(server.seq == before, "nothing had to be sent again")
    }

    /// Two devices post one occurrence from different versions of the rule,
    /// both at stamp 0, and B's send lands between A's pull and A's send.
    @Test func aTieAtStampZeroWithDifferentDataEndsTheSameOnBoth() async throws {
        let (server, _, a, b, _) = try await twoDevices()
        let rent = try #require(b.store.liveRules().first { $0.title == "Rent" })
        b.store.updateRule(rent) { $0.amountMinor = rs(21_000) }
        b.dayTick(jan10)
        a.dayTick(jan10) // still thinks rent is 20,000

        server.onNextPush = { await b.sync() }
        await a.sync()
        let key = BudgetEngine.occurrenceKey(rent.id, DayKey(20_270_105))
        let aRent = try #require(a.store.liveEntries().first { $0.occurrenceKey == key })
        let bRent = try #require(b.store.liveEntries().first { $0.occurrenceKey == key })
        #expect(aRent.amountMinor == bRent.amountMinor)
        #expect(aRent.amountMinor == rs(21_000))
        await b.sync()
        await a.sync()
        expectNoDoubledOccurrences(a.store)
        expectSameMoney(a.store, b.store, "after a tie at stamp 0")
    }

    // MARK: Pausing

    @Test func signingOutMidRoundAppliesNothing() async throws {
        let (server, account, _, _, _) = try await twoDevices()
        let c = try Device(server: server, account: account)
        server.onNextPull = { account.syncUserID = nil }
        await c.sync()
        #expect(!c.store.hasUserData())
        #expect(c.bindings.load() == nil)
        #expect(c.engine.status == .off)
    }

    @Test func proRequiredPausesButOfflineDoesNot() async throws {
        let (server, account, a, _, _) = try await twoDevices()
        server.proRequired = true
        await a.sync()
        #expect(a.engine.status == .proRequired)
        #expect(account.planChecks == 1)
        let pulls = server.pulls
        await a.engine.syncNow(manual: false)
        #expect(server.pulls == pulls, "paused until the plan changes")

        server.proRequired = false
        server.offline = true
        a.engine.accountChanged()
        await a.engine.syncNow(manual: false)
        #expect(a.engine.status == .unreachable)
        await a.engine.syncNow(manual: false)
        #expect(server.pulls == pulls + 2, "offline rounds keep trying")
    }

    @Test func notProMeansOff() async throws {
        let server = MemorySyncServer()
        let account = FakeAccount(pro: false)
        let a = try Device(server: server, account: account)
        await a.sync()
        #expect(a.engine.status == .off)
        #expect(server.pulls == 0)
    }

    // MARK: Screens' needs

    @Test func erasingWhileSyncingErasesEveryDevice() async throws {
        let (_, _, a, b, _) = try await twoDevices()
        #expect(a.engine.erasesEverywhere)
        await a.engine.eraseEverywhere(today: DayKey(20_261_205))
        await b.sync()

        for device in [a, b] {
            #expect(device.store.liveEntries().isEmpty)
            #expect(device.store.liveRules().isEmpty)
            #expect(device.store.liveCards().isEmpty)
            #expect(device.store.livePersonas().isEmpty)
            #expect(device.store.liveTrips().isEmpty)
            let profile = try #require(device.store.existingProfile())
            #expect(!profile.onboardingDone, "both devices go back to setup")
            #expect(profile.openingBalanceMinor == 0)
            #expect(device.store.liveCategories().count == DefaultCategories.all.count)
            #expect(device.store.budgetSummary(today: DayKey(20_261_205)).left == 0)
        }
        #expect(a.store.unsentChanges().isEmpty)

        // Nothing comes back: the rules are gone, so nothing is posted again.
        a.dayTick(jan10)
        b.dayTick(jan10)
        await a.sync()
        await b.sync()
        #expect(a.store.liveEntries().isEmpty && b.store.liveEntries().isEmpty)
    }

    @Test func erasingOnlyReachesEveryDeviceWhenThisOneSyncs() async throws {
        let server = MemorySyncServer()
        let account = FakeAccount()
        let device = try Device(server: server, account: account)
        #expect(!device.engine.erasesEverywhere, "not bound yet")
        await device.sync()
        #expect(device.engine.erasesEverywhere)
        #expect(device.engine.boundUserID == "ana")

        account.syncUserID = nil
        device.engine.accountChanged()
        #expect(!device.engine.erasesEverywhere, "signed out")
        account.syncUserID = "ana"
        device.engine.accountChanged()
        device.engine.storeErased()
        #expect(device.engine.boundUserID == nil)
        #expect(!device.engine.erasesEverywhere)
    }

    @Test func notNowIsRememberedUntilTheQuestionChanges() async throws {
        let account = FakeAccount(user: "ana")
        let server = AccountRoutedServer(account: account)
        let device = try Device(server: server, account: account)
        _ = Filled(device.store)
        await device.sync()

        account.syncUserID = "ben"
        device.engine.accountChanged()
        await device.sync()
        #expect(device.engine.status == .needsChoice(.otherAccount(accountHasData: false)), "Ben's account is empty")
        #expect(!device.engine.choiceDismissed)
        device.engine.dismissChoice()
        #expect(device.engine.choiceDismissed)

        // Another account: a new question, asked afresh.
        let other = try Device(server: server.server(for: "cy"), account: FakeAccount(user: "cy"))
        _ = Filled(other.store)
        await other.sync()
        account.syncUserID = "cy"
        device.engine.accountChanged()
        await device.sync()
        #expect(device.engine.status == .needsChoice(.otherAccount(accountHasData: true)))
        #expect(!device.engine.choiceDismissed)
    }

    // MARK: How long the server keeps things

    @Test func aWipedServerCopyIsSentAgainByEveryDevice() async throws {
        let (server, _, a, b, _) = try await twoDevices()
        let held = server.records.count
        let numberBefore = server.seq
        server.wipe()

        await a.sync()
        #expect(a.engine.status == .idle)
        #expect(server.records.count == held, "A sent everything again")
        #expect(server.seq > numberBefore, "and it took new numbers")
        #expect(a.bindings.load()?.epoch == 2)

        // B sends its copy too; the merge rule finds nothing to change.
        b.store.addEntry(EntryDraft(amountMinor: rs(60), day: DayKey(20_261_205), title: "Tea"))
        await b.sync()
        await a.sync()
        #expect(b.bindings.load()?.epoch == 2)
        expectSameMoney(a.store, b.store, "after both sent everything again")
        #expect(a.store.liveEntries().contains { $0.title == "Tea" })

        // Once in step, a round sends nothing.
        let pushes = server.pushes
        await a.sync()
        #expect(server.pushes == pushes)
    }

    @Test func aBindingFromBeforeEpochsTakesTheServersWithoutSendingAgain() async throws {
        let (server, _, a, _, _) = try await twoDevices()
        var binding = try #require(a.bindings.load())
        binding.epoch = nil
        a.bindings.save(binding)
        let pushes = server.pushes
        await a.sync()
        #expect(a.bindings.load()?.epoch == 1)
        #expect(server.pushes == pushes)
    }

    @Test func aClearedDeleteDeletesTheCopyHereAndIsSkippedWhereThereIsNone() async throws {
        let (server, account, a, b, _) = try await twoDevices()
        let lunch = try #require(a.store.liveEntries().first { $0.title == "Lunch" })
        let id = lunch.id
        a.store.deleteEntry(lunch)
        await a.sync()
        server.clearDeleted(id)
        #expect(server.record(id)?.data == .cleared(.entry))

        // B still has it, and deletes it to match.
        await b.sync()
        #expect(b.engine.status == .idle)
        #expect(!b.store.liveEntries().contains { $0.id == id })
        expectSameMoney(a.store, b.store, "after B took the cleared delete")

        // A new device never had it, and has nothing to delete.
        let c = try Device(server: server, account: account)
        await c.sync()
        #expect(c.engine.status == .idle)
        #expect(!c.store.liveEntries().contains { $0.id == id })
        expectSameMoney(a.store, c.store, "on a new device")
    }

    @Test func aLiveCopyOfAClearedEntryLosesToTheDelete() async throws {
        let (server, account, a, _, _) = try await twoDevices()
        let lunch = try #require(a.store.liveEntries().first { $0.title == "Lunch" })
        let id = lunch.id
        a.store.deleteEntry(lunch)
        await a.sync()
        server.clearDeleted(id)

        // A new device makes a row with the same ID, as the poster does for
        // an occurrence whose delete it never saw, and sends it.
        let c = try Device(server: server, account: account)
        await c.sync()
        c.store.addEntry(EntryDraft(amountMinor: rs(450), day: DayKey(20_261_205), title: "Lunch again"))
        let again = try #require(c.store.liveEntries().first { $0.title == "Lunch again" })
        again.id = id
        c.store.save()
        tick()
        await c.sync()

        #expect(c.engine.status == .idle)
        #expect(!c.store.liveEntries().contains { $0.id == id }, "the delete stands")
        #expect(server.record(id)?.data == .cleared(.entry))
        expectSameMoney(a.store, c.store, "after the delete won")
    }

    @Test func aLapsedPlanOnASyncingDeviceIsCheckedWhenTheAppComesForward() async throws {
        let server = MemorySyncServer()
        let account = FakeAccount()
        let a = try Device(server: server, account: account)
        await a.sync()
        let bed = a.bed
        let engine = SyncEngine(
            store: bed.store, server: server, bindings: a.bindings, account: account, automatic: true
        )
        account.syncIsPro = false
        engine.appBecameActive()
        engine.appWentToBackground()
        await Task.yield()
        try await Task.sleep(for: .milliseconds(50))
        #expect(account.lapsedChecks == 1)

        // A device that never synced with this account doesn't ask.
        a.bindings.clear()
        let fresh = SyncEngine(
            store: bed.store, server: server, bindings: a.bindings, account: account, automatic: true
        )
        fresh.appBecameActive()
        fresh.appWentToBackground()
        try await Task.sleep(for: .milliseconds(50))
        #expect(account.lapsedChecks == 1)
    }

    @Test func aRecordWithNothingInItReadsAsClearedOnlyWhenDeleted() throws {
        let id = UUID()
        let cleared = #"{"collection":"entry","id":"\#(id.uuidString.lowercased())","updatedAt":5,"deletedAt":5,"data":{}}"#
        let change = try JSONDecoder().decode(SyncChange.self, from: Data(cleared.utf8))
        #expect(change.data == .cleared(.entry))
        #expect(change.id == id)
        #expect(change.deletedAt == 5)

        let live = #"{"collection":"entry","id":"\#(id.uuidString.lowercased())","updatedAt":5,"deletedAt":null,"data":{}}"#
        #expect(throws: (any Error).self) { try JSONDecoder().decode(SyncChange.self, from: Data(live.utf8)) }
    }

    @Test func batchesStayUnderTheServersLimits() throws {
        let doc = PersonaDoc(createdAt: 0, name: String(repeating: "x", count: 5_000), emoji: "", colorHex: "000000", isArchived: false)
        let changes = (0..<600).map { _ in SyncChange(id: UUID(), updatedAt: 1, deletedAt: nil, data: .persona(doc)) }
        let batches = SyncEngine.batches(changes)
        #expect(batches.flatMap { $0 }.count == 600)
        for batch in batches {
            #expect(batch.count <= SyncEngine.batchCount)
            #expect(try JSONEncoder().encode(batch).count < 1_000_000)
        }
    }
}

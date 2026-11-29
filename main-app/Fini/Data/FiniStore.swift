import FiniCore
import Foundation
import OSLog
import SwiftData

/// One participant's share while an entry is being edited. `persona == nil` is the user.
struct ShareDraft: Hashable {
    var persona: Persona?
    var amountMinor: Int
}

/// Everything needed to create or update a ledger entry.
struct EntryDraft {
    var kind: EntryKind = .expense
    var amountMinor: Int = 0
    var day: DayKey
    var title: String = ""
    var note: String = ""
    var category: SpendCategory?
    var card: CreditCard?
    var trip: Trip?
    var paidBy: Persona?
    var counterparty: Persona?
    var direction: FlowDirection?
    var shares: [ShareDraft] = []
    /// The amount in another currency, when the entry was made in one.
    var foreignAmountMinor: Int?
    var foreignCurrencyCode: String?
    /// `amountMinor` is a guess awaiting the real figure.
    var isEstimate: Bool = false
    /// Paid out of the trip's forex balance.
    var fromForex: Bool = false
    /// For a forex convert-back: what the forex sold had cost.
    var forexBookMinor: Int?
}

/// The only place that writes to the database.
///
/// Every change stamps `updatedAt` and marks the row unsent, and deletes are
/// soft (`deletedAt` is set, the row stays), which is what sync needs. The
/// one write that skips this is the poster's `postedThroughDayKey`: if that
/// daily bookkeeping marked the rule changed, a stale device could overwrite
/// a real edit to the rule. Sync merges that field by taking the larger.
@MainActor
@Observable
final class FiniStore {
    @ObservationIgnored let context: ModelContext
    @ObservationIgnored private let log = Logger(subsystem: "app.fini.Fini", category: "store")

    init(context: ModelContext) {
        self.context = context
    }

    // MARK: - Basics

    /// Called after a save that changed something, so sync can send it soon.
    /// Not called while `localSavesSilenced` is set.
    @ObservationIgnored var onLocalSave: (() -> Void)?
    /// Set by sync around its own work, so applying what arrived from the
    /// server doesn't start another round.
    @ObservationIgnored var localSavesSilenced = false

    func save() {
        let changed = context.hasChanges
        do {
            try context.save()
        } catch {
            log.error("Save failed: \(error.localizedDescription)")
            return
        }
        if changed, !localSavesSilenced { onLocalSave?() }
    }

    /// Runs `work` without telling sync about the saves it makes.
    func silencingLocalSaves<T>(_ work: () throws -> T) rethrows -> T {
        let was = localSavesSilenced
        localSavesSilenced = true
        defer { localSavesSilenced = was }
        return try work()
    }

    /// Records that the row was changed: a new stamp, and a change to send.
    /// The stamp only moves forward, even if this device's clock is behind
    /// the one that stamped the row last.
    func touch(_ model: some SyncedModel) {
        model.updatedAt = SyncStamp.next(after: model.updatedAt, now: .now)
        model.isSynced = false
    }

    func softDelete(_ model: some SyncedModel) {
        let stamp = SyncStamp.next(after: model.updatedAt, now: .now)
        model.deletedAt = stamp
        model.updatedAt = stamp
        model.isSynced = false
    }

    func fetch<T: PersistentModel>(_ descriptor: FetchDescriptor<T>) -> [T] {
        do {
            return try context.fetch(descriptor)
        } catch {
            log.error("Fetch failed: \(error.localizedDescription)")
            return []
        }
    }

    // MARK: - Reads

    func liveEntries() -> [LedgerEntry] {
        fetch(FetchDescriptor(predicate: LedgerEntry.live, sortBy: [SortDescriptor(\.createdAt)]))
    }

    func liveRules() -> [RecurringRule] {
        fetch(FetchDescriptor(predicate: RecurringRule.live, sortBy: [SortDescriptor(\.createdAt)]))
    }

    func liveCards() -> [CreditCard] {
        fetch(FetchDescriptor(predicate: CreditCard.live, sortBy: [SortDescriptor(\.createdAt)]))
    }

    func livePersonas() -> [Persona] {
        fetch(FetchDescriptor(predicate: Persona.live, sortBy: [SortDescriptor(\.createdAt)]))
    }

    func liveTrips() -> [Trip] {
        fetch(FetchDescriptor(predicate: Trip.live, sortBy: [SortDescriptor(\.startDayKey, order: .reverse)]))
    }

    func liveCategories(kind: EntryKind? = nil) -> [SpendCategory] {
        let all = fetch(FetchDescriptor(predicate: SpendCategory.live, sortBy: [SortDescriptor(\.sortOrder)]))
        guard let kind else { return all }
        return all.filter { $0.kind == kind }
    }

    func existingProfile() -> Profile? {
        fetch(FetchDescriptor(predicate: Profile.live, sortBy: [SortDescriptor(\.createdAt)])).first
    }

    // MARK: - Profile

    /// Returns the profile, creating it on first launch.
    ///
    /// Every device gives the profile the same ID and stamps it as old as can
    /// be, so a fresh install's empty profile never overwrites a real one
    /// when it syncs.
    @discardableResult
    func ensureProfile(today: DayKey) -> Profile {
        if let profile = existingProfile() { return profile }
        let profile = Profile(
            currencyCode: Locale.current.currency?.identifier ?? "USD",
            openingDayKey: today.value
        )
        profile.id = DerivedID.profile
        profile.updatedAt = SyncStamp.floor
        context.insert(profile)
        save()
        return profile
    }

    func updateProfile(_ profile: Profile, _ change: (Profile) -> Void) {
        change(profile)
        touch(profile)
        save()
    }

    /// Records the difference between what fini thinks is in the bank and what
    /// the user says is there, as an adjustment entry.
    func correctBalance(to targetMinor: Int, today: DayKey) {
        guard let profile = existingProfile() else { return }
        let current = Ledger.bankBalance(
            opening: profile.openingBalanceMinor,
            entries: liveEntries().map(\.snapshot),
            through: today
        )
        let difference = targetMinor - current
        guard difference != 0 else { return }
        addEntry(EntryDraft(
            kind: .adjustment,
            amountMinor: abs(difference),
            day: today,
            title: "Balance correction",
            direction: difference > 0 ? .inflow : .outflow
        ))
    }

    // MARK: - Categories

    /// Creates the default categories on first launch. Each device gives them
    /// the same IDs, so syncing doesn't double them, and stamps them as old
    /// as can be, so anything a person changed wins.
    func seedCategoriesIfNeeded() {
        var descriptor = FetchDescriptor<SpendCategory>()
        descriptor.fetchLimit = 1
        guard fetch(descriptor).isEmpty else { return }
        for (index, seed) in DefaultCategories.all.enumerated() {
            let category = SpendCategory(
                name: seed.name, symbol: seed.symbol, colorHex: seed.colorHex, kind: seed.kind, sortOrder: index
            )
            category.id = DerivedID.category(kind: seed.kind, name: seed.name)
            category.updatedAt = SyncStamp.floor
            context.insert(category)
        }
        save()
    }

    /// Gives a profile and default categories made before sync existed the
    /// IDs every device now uses for them. Runs at launch, and only while no
    /// row in the store has ever been synced, since the server already knows
    /// a synced row by its ID.
    ///
    /// Stamps are left alone: these rows may hold a person's real setup.
    /// Changing an ID in place keeps every entry and rule that points at the
    /// row (checked in `SwiftDataProbeTests`).
    func adoptDerivedIDsIfNeverSynced() {
        guard !hasEverSynced() else { return }
        var changed = false

        let profiles = fetch(FetchDescriptor<Profile>())
        if !profiles.contains(where: { $0.id == DerivedID.profile }),
           let profile = existingProfile() {
            profile.id = DerivedID.profile
            changed = true
        }

        let categories = fetch(FetchDescriptor<SpendCategory>())
        let taken = Set(categories.map(\.id))
        for seed in DefaultCategories.all {
            let derived = DerivedID.category(kind: seed.kind, name: seed.name)
            guard !taken.contains(derived) else { continue }
            let matches = categories.filter { $0.kind == seed.kind && $0.name == seed.name }
            // Two rows with the same name: leave both, rather than guess.
            guard matches.count == 1, let category = matches.first else { continue }
            category.id = derived
            changed = true
        }

        if changed { save() }
    }

    /// Whether the server has ever taken a row from this store.
    func hasEverSynced() -> Bool {
        func any<T: PersistentModel & SyncedModel>(_ type: T.Type, _ predicate: Predicate<T>) -> Bool {
            var descriptor = FetchDescriptor<T>(predicate: predicate)
            descriptor.fetchLimit = 1
            return !fetch(descriptor).isEmpty
        }
        return any(Profile.self, #Predicate { $0.isSynced })
            || any(SpendCategory.self, #Predicate { $0.isSynced })
            || any(Persona.self, #Predicate { $0.isSynced })
            || any(CreditCard.self, #Predicate { $0.isSynced })
            || any(Trip.self, #Predicate { $0.isSynced })
            || any(RecurringRule.self, #Predicate { $0.isSynced })
            || any(LedgerEntry.self, #Predicate { $0.isSynced })
    }

    // MARK: - Entries

    /// Adds an entry. One a recurring rule posts (it has an `occurrenceKey`)
    /// gets an ID every device works out the same way and the oldest
    /// possible stamp: two devices posting the same occurrence then make the
    /// same record, and a figure a person confirmed elsewhere always wins.
    @discardableResult
    func addEntry(_ draft: EntryDraft, rule: RecurringRule? = nil, occurrenceKey: String? = nil) -> LedgerEntry {
        let entry = LedgerEntry(kind: draft.kind, amountMinor: draft.amountMinor, dayKey: draft.day.value)
        if let occurrenceKey {
            entry.id = DerivedID.occurrence(occurrenceKey)
            entry.updatedAt = SyncStamp.floor
        }
        context.insert(entry)
        apply(draft, to: entry)
        entry.recurringRule = rule
        entry.occurrenceKey = occurrenceKey
        save()
        return entry
    }

    func updateEntry(_ entry: LedgerEntry, with draft: EntryDraft) {
        apply(draft, to: entry)
        touch(entry)
        save()
    }

    func deleteEntry(_ entry: LedgerEntry) {
        for share in entry.shares where share.isLive { softDelete(share) }
        softDelete(entry)
        save()
    }

    func draft(from entry: LedgerEntry) -> EntryDraft {
        EntryDraft(
            kind: entry.kind,
            amountMinor: entry.amountMinor,
            day: entry.day,
            title: entry.title,
            note: entry.note,
            category: entry.category,
            card: entry.card,
            trip: entry.trip,
            paidBy: entry.paidBy,
            counterparty: entry.counterparty,
            direction: entry.direction,
            shares: entry.liveShares.map { ShareDraft(persona: $0.isMine ? nil : $0.persona, amountMinor: $0.amountMinor) },
            foreignAmountMinor: entry.foreignAmountMinor,
            foreignCurrencyCode: entry.foreignCurrencyCode,
            isEstimate: entry.isEstimate,
            fromForex: entry.fromForex,
            forexBookMinor: entry.forexBookMinor
        )
    }

    private func apply(_ draft: EntryDraft, to entry: LedgerEntry) {
        entry.kindRaw = draft.kind.rawValue
        entry.amountMinor = draft.amountMinor
        entry.dayKey = draft.day.value
        entry.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.note = draft.note
        entry.category = draft.category
        entry.trip = draft.trip
        entry.directionRaw = draft.direction?.rawValue
        entry.counterparty = draft.kind == .settlement ? draft.counterparty : nil
        entry.foreignAmountMinor = draft.foreignAmountMinor
        entry.foreignCurrencyCode = draft.foreignAmountMinor == nil ? nil : draft.foreignCurrencyCode
        entry.isEstimate = draft.isEstimate
        entry.forexBookMinor = draft.kind == .forex ? draft.forexBookMinor : nil

        // An expense has exactly one source: forex, the bank, a card, or a person.
        switch draft.kind {
        case .expense:
            // Forex belongs to a trip, so it needs one.
            entry.fromForex = draft.fromForex && draft.trip != nil
            entry.paidBy = entry.fromForex ? nil : draft.paidBy
            // Someone else's payment never touches the user's card.
            entry.card = (entry.paidBy == nil && !entry.fromForex) ? draft.card : nil
        case .cardPayment:
            entry.fromForex = false
            entry.paidBy = nil
            entry.card = draft.card
        case .income, .settlement, .adjustment, .forex:
            entry.fromForex = false
            entry.paidBy = nil
            entry.card = nil
        }

        for old in entry.shares where old.isLive { softDelete(old) }
        guard draft.kind == .expense else { return }
        // A "split" with only the user in it is just an ordinary expense.
        let onlyMe = draft.shares.count == 1 && draft.shares[0].persona == nil
        guard !onlyMe else { return }
        for (index, share) in draft.shares.enumerated() {
            let row = SplitShare(persona: share.persona, amountMinor: share.amountMinor, sortOrder: index)
            context.insert(row)
            row.entry = entry
        }
    }

    // MARK: - Recurring rules

    @discardableResult
    func addRule(
        title: String, kind: EntryKind, amountMinor: Int, frequency: Frequency, interval: Int = 1,
        start: DayKey, end: DayKey? = nil, category: SpendCategory? = nil, card: CreditCard? = nil,
        isVariable: Bool = false
    ) -> RecurringRule {
        let rule = RecurringRule(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            kind: kind, amountMinor: amountMinor, frequency: frequency, interval: interval,
            startDayKey: start.value, endDayKey: end?.value,
            category: category, card: kind == .expense ? card : nil
        )
        rule.isVariable = isVariable
        context.insert(rule)
        save()
        return rule
    }

    func updateRule(_ rule: RecurringRule, _ change: (RecurringRule) -> Void) {
        change(rule)
        if rule.kind != .expense { rule.card = nil }
        touch(rule)
        save()
    }

    func setPaused(_ rule: RecurringRule, _ paused: Bool) {
        rule.isPaused = paused
        touch(rule)
        save()
    }

    /// Removes the rule. Entries it already posted stay in the ledger.
    func deleteRule(_ rule: RecurringRule) {
        softDelete(rule)
        save()
    }

    // MARK: - Cards

    @discardableResult
    func addCard(
        name: String, last4: String = "", limitMinor: Int? = nil, billingDay: Int, dueDay: Int,
        owedMinor: Int = 0, billedMinor: Int = 0, today: DayKey, colorHex: String = Palette.next(0)
    ) -> CreditCard {
        let card = CreditCard(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines), last4: last4, limitMinor: limitMinor,
            billingDay: billingDay, dueDay: dueDay,
            openingOwedMinor: owedMinor, openingStatementMinor: min(billedMinor, owedMinor),
            openingDayKey: today.value, colorHex: colorHex
        )
        context.insert(card)
        save()
        return card
    }

    func updateCard(_ card: CreditCard, _ change: (CreditCard) -> Void) {
        change(card)
        card.openingStatementMinor = min(card.openingStatementMinor, max(card.openingOwedMinor, 0))
        touch(card)
        save()
    }

    @discardableResult
    func payCard(_ card: CreditCard, amountMinor: Int, day: DayKey) -> LedgerEntry {
        addEntry(EntryDraft(kind: .cardPayment, amountMinor: amountMinor, day: day, title: "\(card.name) bill", card: card))
    }

    /// Removes the card. Recurring bills that were charged to it move to the
    /// bank, so they keep counting against what's left instead of vanishing.
    func deleteCard(_ card: CreditCard) {
        for rule in liveRules() where rule.card?.id == card.id {
            rule.card = nil
            touch(rule)
        }
        softDelete(card)
        save()
    }

    // MARK: - Personas

    @discardableResult
    func addPersona(name: String, emoji: String = "", colorHex: String? = nil) -> Persona {
        let count = livePersonas().count
        let persona = Persona(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            emoji: emoji,
            colorHex: colorHex ?? Palette.next(count)
        )
        context.insert(persona)
        save()
        return persona
    }

    func updatePersona(_ persona: Persona, _ change: (Persona) -> Void) {
        change(persona)
        touch(persona)
        save()
    }

    func deletePersona(_ persona: Persona) {
        softDelete(persona)
        save()
    }

    /// Records money changing hands with a persona.
    /// `.inflow` = they paid the user; `.outflow` = the user paid them.
    @discardableResult
    func settle(
        with persona: Persona, amountMinor: Int, direction: FlowDirection, day: DayKey, trip: Trip? = nil
    ) -> LedgerEntry {
        addEntry(EntryDraft(
            kind: .settlement,
            amountMinor: amountMinor,
            day: day,
            title: direction == .inflow ? "\(persona.name) paid you" : "You paid \(persona.name)",
            trip: trip,
            counterparty: persona,
            direction: direction
        ))
    }

    // MARK: - Trips

    @discardableResult
    func addTrip(
        name: String, emoji: String = "", start: DayKey, end: DayKey? = nil, budgetMinor: Int? = nil,
        members: [Persona] = [], currencyCode: String? = nil
    ) -> Trip {
        let trip = Trip(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines), emoji: emoji,
            startDayKey: start.value, endDayKey: end?.value, budgetMinor: budgetMinor
        )
        context.insert(trip)
        trip.currencyCode = currencyCode
        trip.members = members
        save()
        return trip
    }

    func updateTrip(_ trip: Trip, _ change: (Trip) -> Void) {
        change(trip)
        touch(trip)
        save()
    }

    func endTrip(_ trip: Trip, on day: DayKey) {
        trip.endDayKey = max(day.value, trip.startDayKey)
        touch(trip)
        save()
    }

    /// Removes the trip, unless it still holds forex: that money would become
    /// invisible. Convert it back (or spend it) first. Returns whether it was deleted.
    @discardableResult
    func deleteTrip(_ trip: Trip) -> Bool {
        guard forexStatus(for: trip).balanceForeign == 0 else { return false }
        softDelete(trip)
        save()
        return true
    }

    // MARK: - Forex

    /// The trip's forex position. Pass `excluding` when working out what an
    /// entry being edited can draw on.
    func forexStatus(for trip: Trip, excluding entry: LedgerEntry? = nil) -> ForexStatus {
        let snapshots = liveEntries()
            .filter { $0.trip?.id == trip.id && $0.id != entry?.id }
            .map(\.snapshot)
        return Forex.status(entries: snapshots)
    }

    /// Records buying forex for a trip: the rupees paid and the foreign
    /// currency received. Charges are simply inside the difference.
    @discardableResult
    func buyForex(for trip: Trip, paidMinor: Int, receivedForeignMinor: Int, day: DayKey) -> LedgerEntry {
        addEntry(EntryDraft(
            kind: .forex, amountMinor: paidMinor, day: day, title: "Bought forex",
            trip: trip, direction: .outflow,
            foreignAmountMinor: receivedForeignMinor, foreignCurrencyCode: trip.currencyCode
        ))
    }

    /// Records converting forex back: the foreign currency sold and the rupees
    /// received. Returns nil if the trip doesn't hold that much.
    @discardableResult
    func convertForexBack(for trip: Trip, foreignMinor: Int, receivedMinor: Int, day: DayKey) -> LedgerEntry? {
        let status = forexStatus(for: trip)
        guard foreignMinor > 0, foreignMinor <= status.balanceForeign else { return nil }
        return addEntry(EntryDraft(
            kind: .forex, amountMinor: receivedMinor, day: day, title: "Converted forex back",
            trip: trip, direction: .inflow,
            foreignAmountMinor: foreignMinor, foreignCurrencyCode: trip.currencyCode,
            forexBookMinor: Forex.bookValue(
                of: foreignMinor, balanceForeign: status.balanceForeign, bookValue: status.bookValue
            )
        ))
    }

    // MARK: - Estimates

    /// Replaces an estimated amount with what really moved.
    /// Split shares keep their proportions. For a rule whose amount varies,
    /// the newest confirmed figure becomes the next estimate.
    func confirm(_ entry: LedgerEntry, amountMinor: Int) {
        let shares = entry.liveShares
        if !shares.isEmpty, amountMinor != entry.amountMinor {
            let scaled = SplitCalculator.rescale(
                shares.map { Share(personaID: $0.isMine ? nil : $0.persona?.id, amount: $0.amountMinor) },
                to: amountMinor
            )
            for (row, share) in zip(shares, scaled) {
                row.amountMinor = share.amount
                touch(row)
            }
        }
        entry.amountMinor = amountMinor
        entry.isEstimate = false
        touch(entry)

        if let rule = entry.recurringRule, rule.isLive, rule.isVariable {
            let newest = liveEntries()
                .filter { $0.recurringRule?.id == rule.id }
                .map(\.dayKey).max()
            if newest == entry.dayKey {
                rule.amountMinor = amountMinor
                touch(rule)
            }
        }
        save()
    }

    /// Entries still waiting for their real amount, oldest first.
    func entriesToConfirm(through today: DayKey) -> [LedgerEntry] {
        liveEntries()
            .filter { $0.isEstimate && $0.dayKey <= today.value }
            .sorted { $0.dayKey < $1.dayKey }
    }

    /// The trip a new entry on `day` should default to: the most recently
    /// started live trip that covers the day.
    func activeTrip(on day: DayKey) -> Trip? {
        liveTrips().filter { $0.covers(day) }.max { $0.startDayKey < $1.startDayKey }
    }

    // MARK: - Calculations

    func budgetSummary(today: DayKey) -> BudgetSummary {
        Calc.budget(
            profile: existingProfile(), entries: liveEntries(), rules: liveRules(),
            cards: liveCards(), personas: livePersonas(), today: today
        )
    }

    /// Wipes every row from this device ("Erase all data" in Settings).
    /// Once sync exists this will also need to tell the server.
    ///
    /// Rows are deleted one by one: SwiftData's batch delete refuses models
    /// whose relationships have inverses (split shares, trip members).
    func eraseEverything() {
        do {
            try deleteAll(LedgerEntry.self) // cascades to its split shares
            try deleteAll(SplitShare.self)
            try deleteAll(RecurringRule.self)
            try deleteAll(Trip.self)
            try deleteAll(CreditCard.self)
            try deleteAll(Persona.self)
            try deleteAll(SpendCategory.self)
            try deleteAll(Profile.self)
            try context.save()
        } catch {
            log.error("Erase failed: \(error.localizedDescription)")
        }
    }

    private func deleteAll<T: PersistentModel>(_ type: T.Type) throws {
        for object in try context.fetch(FetchDescriptor<T>()) {
            context.delete(object)
        }
    }
}

/// Calculations over fetched models. Views call these with `@Query` results.
enum Calc {
    static func budget(
        profile: Profile?, entries: [LedgerEntry], rules: [RecurringRule], cards: [CreditCard],
        personas: [Persona], today: DayKey
    ) -> BudgetSummary {
        BudgetEngine.summary(BudgetInput(
            openingBalance: profile?.openingBalanceMinor ?? 0,
            cycleStartDay: profile?.cycleStartDay ?? 1,
            today: today,
            entries: entries.map(\.snapshot),
            rules: rules.map(\.snapshot),
            cards: cards.map(\.snapshot),
            personaIDs: Set(personas.map(\.id))
        ))
    }

    static func cardStatus(_ card: CreditCard, entries: [LedgerEntry], today: DayKey) -> CardStatus {
        let mine = entries.filter { $0.card?.id == card.id }.map(\.snapshot)
        return CardCycle.status(card: card.snapshot, entries: mine, today: today)
    }

    /// What each persona owes the user (negative = the user owes them).
    static func personaBalances(entries: [LedgerEntry], today: DayKey) -> [UUID: Int] {
        Ledger.personaBalances(entries: entries.map(\.snapshot), through: today)
    }

    static func tripSummary(_ trip: Trip, entries: [LedgerEntry]) -> TripSummary {
        TripSummarizer.summary(entries: entries.filter { $0.trip?.id == trip.id }.map(\.snapshot))
    }

    static func forexStatus(_ trip: Trip, entries: [LedgerEntry], excluding: LedgerEntry? = nil) -> ForexStatus {
        Forex.status(entries: entries.filter { $0.trip?.id == trip.id && $0.id != excluding?.id }.map(\.snapshot))
    }
}

/// Colours handed out to new personas and cards, in order.
enum Palette {
    static let all = ["3E9BFF", "F5A524", "46C46E", "A66BFF", "FF6FB1", "23C4C4", "FF8A3D", "E5484D"]

    static func next(_ index: Int) -> String {
        all[((index % all.count) + all.count) % all.count]
    }
}

struct CategorySeed {
    let name: String
    let symbol: String
    let colorHex: String
    let kind: EntryKind
}

enum DefaultCategories {
    static let all: [CategorySeed] = [
        CategorySeed(name: "Food", symbol: "fork.knife", colorHex: "FF8A3D", kind: .expense),
        CategorySeed(name: "Groceries", symbol: "cart.fill", colorHex: "46C46E", kind: .expense),
        CategorySeed(name: "Transport", symbol: "car.fill", colorHex: "3E9BFF", kind: .expense),
        CategorySeed(name: "Shopping", symbol: "bag.fill", colorHex: "FF6FB1", kind: .expense),
        CategorySeed(name: "Bills", symbol: "bolt.fill", colorHex: "F5A524", kind: .expense),
        CategorySeed(name: "Home", symbol: "house.fill", colorHex: "A66BFF", kind: .expense),
        CategorySeed(name: "Fun", symbol: "gamecontroller.fill", colorHex: "E5484D", kind: .expense),
        CategorySeed(name: "Health", symbol: "cross.case.fill", colorHex: "23C4C4", kind: .expense),
        CategorySeed(name: "Travel", symbol: "airplane", colorHex: "3E9BFF", kind: .expense),
        CategorySeed(name: "Subscriptions", symbol: "repeat", colorHex: "A66BFF", kind: .expense),
        CategorySeed(name: "Other", symbol: "square.grid.2x2.fill", colorHex: "8A8A8E", kind: .expense),
        CategorySeed(name: "Salary", symbol: "banknote.fill", colorHex: "46C46E", kind: .income),
        CategorySeed(name: "Freelance", symbol: "laptopcomputer", colorHex: "3E9BFF", kind: .income),
        CategorySeed(name: "Gift", symbol: "gift.fill", colorHex: "FF6FB1", kind: .income),
        CategorySeed(name: "Other income", symbol: "plus.circle.fill", colorHex: "8A8A8E", kind: .income),
    ]
}

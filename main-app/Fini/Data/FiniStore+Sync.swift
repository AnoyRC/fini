import FiniCore
import Foundation
import OSLog
import SwiftData

// What sync needs from the store: the rows with changes to send, a way to
// take a record that arrived from the server, and a way to note what the
// server has taken. Deciding which copy wins is the sync engine's job; these
// methods do what they are told.

private let syncLog = Logger(subsystem: "app.fini.Fini", category: "sync")

/// Every syncing row in the store, by ID, deleted ones included.
@MainActor
struct SyncRows {
    var profiles: [UUID: Profile] = [:]
    var categories: [UUID: SpendCategory] = [:]
    var personas: [UUID: Persona] = [:]
    var cards: [UUID: CreditCard] = [:]
    var trips: [UUID: Trip] = [:]
    var rules: [UUID: RecurringRule] = [:]
    var entries: [UUID: LedgerEntry] = [:]

    func row(_ collection: SyncCollection, _ id: UUID) -> (any SyncedModel)? {
        switch collection {
        case .profile: profiles[id]
        case .category: categories[id]
        case .persona: personas[id]
        case .card: cards[id]
        case .trip: trips[id]
        case .rule: rules[id]
        case .entry: entries[id]
        }
    }

    var all: [any SyncedModel] {
        let groups: [[any SyncedModel]] = [
            Array(profiles.values), Array(categories.values), Array(personas.values), Array(cards.values),
            Array(trips.values), Array(rules.values), Array(entries.values),
        ]
        return groups.flatMap { $0 }
    }
}

private func byID<T: SyncedModel>(_ rows: [T]) -> [UUID: T] {
    // If a store ever held two rows with one ID, the first one is used.
    Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
}

private func change(of row: any SyncedModel) -> SyncChange? {
    switch row {
    case let row as Profile: row.syncChange
    case let row as SpendCategory: row.syncChange
    case let row as Persona: row.syncChange
    case let row as CreditCard: row.syncChange
    case let row as Trip: row.syncChange
    case let row as RecurringRule: row.syncChange
    case let row as LedgerEntry: row.syncChange
    default: nil
    }
}

extension FiniStore {
    func syncRows() -> SyncRows {
        SyncRows(
            profiles: byID(fetch(FetchDescriptor<Profile>())),
            categories: byID(fetch(FetchDescriptor<SpendCategory>())),
            personas: byID(fetch(FetchDescriptor<Persona>())),
            cards: byID(fetch(FetchDescriptor<CreditCard>())),
            trips: byID(fetch(FetchDescriptor<Trip>())),
            rules: byID(fetch(FetchDescriptor<RecurringRule>())),
            entries: byID(fetch(FetchDescriptor<LedgerEntry>()))
        )
    }

    // MARK: - Sending

    /// Every row with a change the server hasn't taken, in apply order.
    func unsentChanges() -> [SyncChange] {
        var changes: [SyncChange] = []
        changes += fetch(FetchDescriptor<Profile>(predicate: #Predicate { !$0.isSynced })).map(\.syncChange)
        changes += fetch(FetchDescriptor<SpendCategory>(predicate: #Predicate { !$0.isSynced })).map(\.syncChange)
        changes += fetch(FetchDescriptor<Persona>(predicate: #Predicate { !$0.isSynced })).map(\.syncChange)
        changes += fetch(FetchDescriptor<CreditCard>(predicate: #Predicate { !$0.isSynced })).map(\.syncChange)
        changes += fetch(FetchDescriptor<Trip>(predicate: #Predicate { !$0.isSynced })).map(\.syncChange)
        changes += fetch(FetchDescriptor<RecurringRule>(predicate: #Predicate { !$0.isSynced })).map(\.syncChange)
        changes += fetch(FetchDescriptor<LedgerEntry>(predicate: #Predicate { !$0.isSynced })).map(\.syncChange)
        return changes
    }

    /// Every syncing row, sent or not, in apply order, then by ID, so the
    /// same store always gives the same list.
    func allChanges() -> [SyncChange] {
        syncRows().all.compactMap(change(of:)).sorted {
            ($0.collection.applyOrder, $0.id.uuidString) < ($1.collection.applyOrder, $1.id.uuidString)
        }
    }

    /// Notes that the server has taken these records. A row the person has
    /// edited since its copy was sent keeps its newer change to send.
    func markSynced(_ sent: [SyncChange]) {
        let rows = syncRows()
        for change in sent {
            guard let row = rows.row(change.collection, change.id) else { continue }
            if SyncStamp.millis(row.updatedAt) == change.updatedAt {
                row.isSynced = true
            }
        }
        save()
    }

    // MARK: - First sync

    /// Whether this store holds anything a person made: any entry, rule,
    /// card, person or trip (deleted ones count), or a finished setup. The
    /// default categories and an untouched profile don't count.
    func hasUserData() -> Bool {
        func any<T: PersistentModel>(_ type: T.Type) -> Bool {
            var descriptor = FetchDescriptor<T>()
            descriptor.fetchLimit = 1
            return !fetch(descriptor).isEmpty
        }
        if any(LedgerEntry.self) || any(RecurringRule.self) || any(CreditCard.self)
            || any(Persona.self) || any(Trip.self) {
            return true
        }
        return fetch(FetchDescriptor<Profile>()).contains { $0.onboardingDone }
    }

    /// Marks every row as needing to be sent, for when this store's data is
    /// to become an account's (or the account it was synced with is gone).
    func markAllUnsent() {
        for row in syncRows().all { row.isSynced = false }
        save()
    }

    /// Before a store's data is sent to an empty account: where the account
    /// already holds a row this store also has (only the profile and default
    /// categories can), this store's copy is stamped just past the account's,
    /// so it wins on the server too. Everything is marked to be sent.
    func prepareToKeepThisDevice(over account: [SyncChange]) {
        let rows = syncRows()
        for change in account {
            guard let row = rows.row(change.collection, change.id), change.deletedAt == nil else { continue }
            let local = SyncStamp.millis(row.updatedAt)
            if local <= change.updatedAt {
                row.updatedAt = SyncStamp.date(change.updatedAt + 1)
            }
        }
        for row in rows.all { row.isSynced = false }
        save()
    }

    /// Clears this store's own data before it takes an account's: entries,
    /// their shares, rules, trips, cards and people go for good. The profile
    /// and categories stay, since views hold them, and are overwritten by the
    /// account's copies.
    func removeUserDataForReplace() {
        do {
            for entry in try context.fetch(FetchDescriptor<LedgerEntry>()) { context.delete(entry) }
            for share in try context.fetch(FetchDescriptor<SplitShare>()) { context.delete(share) }
            for rule in try context.fetch(FetchDescriptor<RecurringRule>()) { context.delete(rule) }
            for trip in try context.fetch(FetchDescriptor<Trip>()) { context.delete(trip) }
            for card in try context.fetch(FetchDescriptor<CreditCard>()) { context.delete(card) }
            for persona in try context.fetch(FetchDescriptor<Persona>()) { context.delete(persona) }
            try context.save()
        } catch {
            syncLog.error("Clearing data before a replace failed: \(error.localizedDescription)")
        }
    }

    /// "Erase all data" for a store that syncs: every entry, rule, card,
    /// person and trip is deleted the normal way, so the deletes reach every
    /// device, and the profile goes back to a fresh setup. Categories stay.
    /// The profile is reset, not deleted, because a delete is final and the
    /// person will set up again.
    func eraseThroughSync(today: DayKey) {
        let rows = syncRows()
        for entry in rows.entries.values where entry.isLive {
            for share in entry.shares where share.isLive { softDelete(share) }
            softDelete(entry)
        }
        for rule in rows.rules.values where rule.isLive { softDelete(rule) }
        for trip in rows.trips.values where trip.isLive { softDelete(trip) }
        for card in rows.cards.values where card.isLive { softDelete(card) }
        for persona in rows.personas.values where persona.isLive { softDelete(persona) }
        for profile in rows.profiles.values where profile.isLive {
            profile.displayName = ""
            profile.currencyCode = Locale.current.currency?.identifier ?? "USD"
            profile.openingBalanceMinor = 0
            profile.openingDayKey = today.value
            profile.cycleStartDay = 1
            profile.onboardingDone = false
            touch(profile)
        }
        save()
    }

    /// The poster's bookkeeping from another device, for rules whose local
    /// copy won: keeps the furthest day either has posted through, without
    /// marking the rule changed. The caller saves.
    func keepFurthestPostedThrough(_ changes: [SyncChange]) {
        let rules = changes.isEmpty ? [:] : syncRows().rules
        for change in changes {
            guard case .rule(let doc) = change.data, let arriving = doc.postedThroughDayKey,
                  let rule = rules[change.id] else { continue }
            rule.postedThroughDayKey = max(rule.postedThroughDayKey ?? 0, arriving)
        }
    }

    // MARK: - Receiving

    /// Takes records that arrived from the server, in place, all in one go:
    /// nothing else on the main actor runs in the middle, so the poster never
    /// sees rules that have arrived before their entries.
    ///
    /// A record whose row doesn't exist creates it. One whose row exists
    /// overwrites it field by field: a row is never deleted and inserted
    /// again, because views hold live model objects. A record that is the
    /// same as an already-synced row (the server echoing this device's own
    /// send) is skipped.
    func applySynced(_ changes: [SyncChange]) {
        var rows = syncRows()
        let ordered = changes.enumerated()
            .sorted { ($0.element.collection.applyOrder, $0.offset) < ($1.element.collection.applyOrder, $1.offset) }
            .map(\.element)
        for change in ordered {
            apply(change, rows: &rows)
        }
        save()
    }

    private func apply(_ change: SyncChange, rows: inout SyncRows) {
        if let existing = rows.row(change.collection, change.id),
           existing.isSynced,
           SyncStamp.millis(existing.updatedAt) == change.updatedAt,
           existing.deletedAt.map(SyncStamp.millis) == change.deletedAt {
            return
        }

        func resolve<T>(_ text: String?, in table: [UUID: T], _ what: String) -> T? {
            guard let text else { return nil }
            guard let id = UUID(uuidString: text), let found = table[id] else {
                // Everything a record points at is applied before it, so this
                // should not happen. The link is dropped rather than guessed.
                syncLog.error("A synced \(change.collection.rawValue) points at a missing \(what)")
                return nil
            }
            return found
        }

        let row: any SyncedModel
        switch change.data {
        case .cleared:
            // Only the fact that it was deleted is left. A copy here is
            // deleted to match; with no copy here there is nothing to do.
            guard let existing = rows.row(change.collection, change.id) else { return }
            row = existing

        case .profile(let doc):
            let profile = rows.profiles[change.id] ?? {
                let made = Profile(currencyCode: doc.currencyCode, openingDayKey: doc.openingDayKey)
                made.id = change.id
                context.insert(made)
                rows.profiles[change.id] = made
                return made
            }()
            profile.displayName = doc.displayName
            profile.currencyCode = doc.currencyCode
            profile.openingBalanceMinor = doc.openingBalanceMinor
            profile.openingDayKey = doc.openingDayKey
            profile.cycleStartDay = doc.cycleStartDay
            profile.onboardingDone = doc.onboardingDone
            row = profile
            row.createdAt = SyncStamp.date(doc.createdAt)

        case .category(let doc):
            let kind = EntryKind(rawValue: doc.kind) ?? .expense
            let category = rows.categories[change.id] ?? {
                let made = SpendCategory(name: doc.name, symbol: doc.symbol, colorHex: doc.colorHex, kind: kind, sortOrder: doc.sortOrder)
                made.id = change.id
                context.insert(made)
                rows.categories[change.id] = made
                return made
            }()
            category.name = doc.name
            category.symbol = doc.symbol
            category.colorHex = doc.colorHex
            category.kindRaw = doc.kind
            category.sortOrder = doc.sortOrder
            category.isArchived = doc.isArchived
            row = category
            row.createdAt = SyncStamp.date(doc.createdAt)

        case .persona(let doc):
            let persona = rows.personas[change.id] ?? {
                let made = Persona(name: doc.name, emoji: doc.emoji, colorHex: doc.colorHex)
                made.id = change.id
                context.insert(made)
                rows.personas[change.id] = made
                return made
            }()
            persona.name = doc.name
            persona.emoji = doc.emoji
            persona.colorHex = doc.colorHex
            persona.isArchived = doc.isArchived
            row = persona
            row.createdAt = SyncStamp.date(doc.createdAt)

        case .card(let doc):
            let card = rows.cards[change.id] ?? {
                let made = CreditCard(name: doc.name, billingDay: doc.billingDay, dueDay: doc.dueDay, openingDayKey: doc.openingDayKey, colorHex: doc.colorHex)
                made.id = change.id
                context.insert(made)
                rows.cards[change.id] = made
                return made
            }()
            card.name = doc.name
            card.last4 = doc.last4
            card.limitMinor = doc.limitMinor
            card.billingDay = doc.billingDay
            card.dueDay = doc.dueDay
            card.openingOwedMinor = doc.openingOwedMinor
            card.openingStatementMinor = doc.openingStatementMinor
            card.openingDayKey = doc.openingDayKey
            card.colorHex = doc.colorHex
            card.isArchived = doc.isArchived
            row = card
            row.createdAt = SyncStamp.date(doc.createdAt)

        case .trip(let doc):
            let trip = rows.trips[change.id] ?? {
                let made = Trip(name: doc.name, emoji: doc.emoji, startDayKey: doc.startDayKey)
                made.id = change.id
                context.insert(made)
                rows.trips[change.id] = made
                return made
            }()
            trip.name = doc.name
            trip.emoji = doc.emoji
            trip.startDayKey = doc.startDayKey
            trip.endDayKey = doc.endDayKey
            trip.budgetMinor = doc.budgetMinor
            trip.currencyCode = doc.currencyCode
            trip.members = doc.memberIds.compactMap { resolve($0, in: rows.personas, "person") }
            row = trip
            row.createdAt = SyncStamp.date(doc.createdAt)

        case .rule(let doc):
            let rule = rows.rules[change.id] ?? {
                let made = RecurringRule(
                    title: doc.title, kind: EntryKind(rawValue: doc.kind) ?? .expense, amountMinor: doc.amountMinor,
                    frequency: Frequency(rawValue: doc.frequency) ?? .monthly, startDayKey: doc.startDayKey
                )
                made.id = change.id
                context.insert(made)
                rows.rules[change.id] = made
                return made
            }()
            rule.title = doc.title
            rule.kindRaw = doc.kind
            rule.amountMinor = doc.amountMinor
            rule.frequencyRaw = doc.frequency
            rule.interval = doc.interval
            rule.startDayKey = doc.startDayKey
            rule.endDayKey = doc.endDayKey
            rule.category = resolve(doc.categoryId, in: rows.categories, "category")
            rule.card = resolve(doc.cardId, in: rows.cards, "card")
            rule.isPaused = doc.isPaused
            rule.isVariable = doc.isVariable
            // Each device's own bookkeeping: whoever won the rest of the
            // record, keep the furthest day either has posted through.
            switch (rule.postedThroughDayKey, doc.postedThroughDayKey) {
            case let (local?, arriving?): rule.postedThroughDayKey = max(local, arriving)
            case (nil, let arriving): rule.postedThroughDayKey = arriving
            case (_, nil): break
            }
            row = rule
            row.createdAt = SyncStamp.date(doc.createdAt)

        case .entry(let doc):
            let kind = EntryKind(rawValue: doc.kind) ?? .expense
            let entry = rows.entries[change.id] ?? {
                let made = LedgerEntry(kind: kind, amountMinor: doc.amountMinor, dayKey: doc.dayKey)
                made.id = change.id
                context.insert(made)
                rows.entries[change.id] = made
                return made
            }()
            entry.kindRaw = doc.kind
            entry.amountMinor = doc.amountMinor
            entry.dayKey = doc.dayKey
            entry.title = doc.title
            entry.note = doc.note
            entry.category = resolve(doc.categoryId, in: rows.categories, "category")
            entry.card = resolve(doc.cardId, in: rows.cards, "card")
            entry.trip = resolve(doc.tripId, in: rows.trips, "trip")
            entry.paidBy = resolve(doc.paidById, in: rows.personas, "person")
            entry.counterparty = resolve(doc.counterpartyId, in: rows.personas, "person")
            entry.directionRaw = doc.direction
            entry.recurringRule = resolve(doc.ruleId, in: rows.rules, "rule")
            entry.occurrenceKey = doc.occurrenceKey
            entry.foreignAmountMinor = doc.foreignAmountMinor
            entry.foreignCurrencyCode = doc.foreignCurrencyCode
            entry.isEstimate = doc.isEstimate
            entry.fromForex = doc.fromForex
            entry.forexBookMinor = doc.forexBookMinor
            replaceShares(of: entry, with: doc.shares, change: change, personas: rows.personas)
            row = entry
            row.createdAt = SyncStamp.date(doc.createdAt)
        }

        row.updatedAt = SyncStamp.date(change.updatedAt)
        row.deletedAt = change.deletedAt.map(SyncStamp.date)
        row.isSynced = true
    }

    /// Does what editing an entry does: retires its current share rows and
    /// adds the record's. Share rows are never sent on their own, so they
    /// are marked as synced.
    private func replaceShares(
        of entry: LedgerEntry, with shares: [ShareDoc], change: SyncChange, personas: [UUID: Persona]
    ) {
        let stamp = SyncStamp.date(change.updatedAt)
        for old in entry.shares where old.isLive {
            old.deletedAt = stamp
            old.updatedAt = stamp
            old.isSynced = true
        }
        for doc in shares.sorted(by: { $0.sortOrder < $1.sortOrder }) {
            let persona = WireID.uuid(doc.personaId).flatMap { personas[$0] }
            if doc.personaId != nil, persona == nil {
                syncLog.error("A synced entry's share points at a missing person")
            }
            let share = SplitShare(persona: persona, amountMinor: doc.amountMinor, sortOrder: doc.sortOrder)
            // A share for a person who can't be found is still not the user's.
            share.isMine = doc.personaId == nil
            share.updatedAt = stamp
            share.isSynced = true
            context.insert(share)
            share.entry = entry
        }
    }
}

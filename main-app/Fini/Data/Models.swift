import FiniCore
import Foundation
import SwiftData

// Every model carries the same sync fields: a stable `id`, `createdAt`,
// `updatedAt`, `deletedAt` for soft deletion, and `isSynced`. Nothing is
// hard-deleted, so fini Pro sync can exchange "rows changed since X".
// Stamps are kept to whole milliseconds, the precision they travel in.
//
// Enums are stored as raw strings and days as `yyyymmdd` integers.
//
// People already have data saved in this shape. Any property added later must
// be optional or have a default written on its declaration, so the saved data
// still opens without a migration step.

protocol SyncedModel: AnyObject {
    var id: UUID { get }
    var createdAt: Date { get set }
    var updatedAt: Date { get set }
    var deletedAt: Date? { get set }
    /// False while the row has a change the server hasn't taken yet. False is
    /// deliberately the "needs sending" value: rows saved before this
    /// property existed open as false, so they are all sent.
    var isSynced: Bool { get set }
}

extension SyncedModel {
    var isLive: Bool { deletedAt == nil }
}

@Model
final class Profile: SyncedModel {
    @Attribute(.unique) var id: UUID
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?
    /// False while this row has a change the server hasn't taken yet.
    var isSynced: Bool = false

    var displayName: String
    var currencyCode: String
    /// Bank balance when fini was set up, in minor units.
    var openingBalanceMinor: Int
    var openingDayKey: Int
    /// Day of the month a budget cycle starts (1–28).
    var cycleStartDay: Int
    var onboardingDone: Bool

    init(currencyCode: String, openingDayKey: Int) {
        self.id = UUID()
        let now = SyncStamp.rounded(.now)
        self.createdAt = now
        self.updatedAt = now
        self.displayName = ""
        self.currencyCode = currencyCode
        self.openingBalanceMinor = 0
        self.openingDayKey = openingDayKey
        self.cycleStartDay = 1
        self.onboardingDone = false
    }
}

@Model
final class SpendCategory: SyncedModel {
    @Attribute(.unique) var id: UUID
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?
    /// False while this row has a change the server hasn't taken yet.
    var isSynced: Bool = false

    var name: String
    /// SF Symbol name.
    var symbol: String
    var colorHex: String
    /// `expense` or `income`.
    var kindRaw: String
    var sortOrder: Int
    var isArchived: Bool

    init(name: String, symbol: String, colorHex: String, kind: EntryKind, sortOrder: Int) {
        self.id = UUID()
        let now = SyncStamp.rounded(.now)
        self.createdAt = now
        self.updatedAt = now
        self.name = name
        self.symbol = symbol
        self.colorHex = colorHex
        self.kindRaw = kind.rawValue
        self.sortOrder = sortOrder
        self.isArchived = false
    }

    var kind: EntryKind { EntryKind(rawValue: kindRaw) ?? .expense }
}

@Model
final class Persona: SyncedModel {
    @Attribute(.unique) var id: UUID
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?
    /// False while this row has a change the server hasn't taken yet.
    var isSynced: Bool = false

    var name: String
    var emoji: String
    var colorHex: String
    var isArchived: Bool
    var trips: [Trip]

    init(name: String, emoji: String, colorHex: String) {
        self.id = UUID()
        let now = SyncStamp.rounded(.now)
        self.createdAt = now
        self.updatedAt = now
        self.name = name
        self.emoji = emoji
        self.colorHex = colorHex
        self.isArchived = false
        self.trips = []
    }
}

@Model
final class CreditCard: SyncedModel {
    @Attribute(.unique) var id: UUID
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?
    /// False while this row has a change the server hasn't taken yet.
    var isSynced: Bool = false

    var name: String
    var last4: String
    var limitMinor: Int?
    /// Day of the month a new billing cycle starts.
    var billingDay: Int
    /// Day of the month the bill is due.
    var dueDay: Int
    /// What was owed when the card was added.
    var openingOwedMinor: Int
    /// The part of the opening amount that had already been billed.
    var openingStatementMinor: Int
    var openingDayKey: Int
    var colorHex: String
    var isArchived: Bool

    init(
        name: String, last4: String = "", limitMinor: Int? = nil, billingDay: Int, dueDay: Int,
        openingOwedMinor: Int = 0, openingStatementMinor: Int = 0, openingDayKey: Int, colorHex: String
    ) {
        self.id = UUID()
        let now = SyncStamp.rounded(.now)
        self.createdAt = now
        self.updatedAt = now
        self.name = name
        self.last4 = last4
        self.limitMinor = limitMinor
        self.billingDay = billingDay
        self.dueDay = dueDay
        self.openingOwedMinor = openingOwedMinor
        self.openingStatementMinor = openingStatementMinor
        self.openingDayKey = openingDayKey
        self.colorHex = colorHex
        self.isArchived = false
    }
}

@Model
final class Trip: SyncedModel {
    @Attribute(.unique) var id: UUID
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?
    /// False while this row has a change the server hasn't taken yet.
    var isSynced: Bool = false

    var name: String
    var emoji: String
    var startDayKey: Int
    /// Last day of the trip, inclusive. `nil` while it is open-ended.
    var endDayKey: Int?
    var budgetMinor: Int?
    /// The currency spent on the trip, when it isn't the home currency.
    /// A trip with one can hold a forex balance.
    var currencyCode: String?
    @Relationship(inverse: \Persona.trips) var members: [Persona]

    init(name: String, emoji: String, startDayKey: Int, endDayKey: Int? = nil, budgetMinor: Int? = nil) {
        self.id = UUID()
        let now = SyncStamp.rounded(.now)
        self.createdAt = now
        self.updatedAt = now
        self.name = name
        self.emoji = emoji
        self.startDayKey = startDayKey
        self.endDayKey = endDayKey
        self.budgetMinor = budgetMinor
        self.members = []
    }

    var liveMembers: [Persona] {
        members.filter(\.isLive).sorted { $0.createdAt < $1.createdAt }
    }

    /// Whether `day` falls inside the trip.
    func covers(_ day: DayKey) -> Bool {
        day.value >= startDayKey && (endDayKey.map { day.value <= $0 } ?? true)
    }
}

@Model
final class RecurringRule: SyncedModel {
    @Attribute(.unique) var id: UUID
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?
    /// False while this row has a change the server hasn't taken yet.
    var isSynced: Bool = false

    var title: String
    /// `income` or `expense`.
    var kindRaw: String
    var amountMinor: Int
    var frequencyRaw: String
    var interval: Int
    var startDayKey: Int
    var endDayKey: Int?
    var category: SpendCategory?
    /// Card the bill is charged to; `nil` means the bank.
    var card: CreditCard?
    var isPaused: Bool
    /// The last day the poster has processed for this rule.
    var postedThroughDayKey: Int?
    /// The amount differs each time (a salary paid in another currency, say).
    /// Each occurrence is posted as an estimate for the user to confirm, and
    /// `amountMinor` follows the last confirmed figure.
    var isVariable: Bool = false

    init(
        title: String, kind: EntryKind, amountMinor: Int, frequency: Frequency, interval: Int = 1,
        startDayKey: Int, endDayKey: Int? = nil, category: SpendCategory? = nil, card: CreditCard? = nil
    ) {
        self.id = UUID()
        let now = SyncStamp.rounded(.now)
        self.createdAt = now
        self.updatedAt = now
        self.title = title
        self.kindRaw = kind.rawValue
        self.amountMinor = amountMinor
        self.frequencyRaw = frequency.rawValue
        self.interval = interval
        self.startDayKey = startDayKey
        self.endDayKey = endDayKey
        self.category = category
        self.card = card
        self.isPaused = false
    }

    var kind: EntryKind { EntryKind(rawValue: kindRaw) ?? .expense }
    var frequency: Frequency { Frequency(rawValue: frequencyRaw) ?? .monthly }

    var recurrence: Recurrence {
        Recurrence(
            frequency: frequency, interval: interval,
            start: DayKey(startDayKey), end: endDayKey.map { DayKey($0) }
        )
    }
}

@Model
final class LedgerEntry: SyncedModel {
    @Attribute(.unique) var id: UUID
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?
    /// False while this row has a change the server hasn't taken yet.
    var isSynced: Bool = false

    var kindRaw: String
    /// Always positive. `kind` and `direction` decide what it does.
    var amountMinor: Int
    var dayKey: Int
    var title: String
    var note: String
    var category: SpendCategory?
    /// Expense: the card charged (`nil` = bank). Card payment: the card paid.
    var card: CreditCard?
    var trip: Trip?
    /// Who paid an expense; `nil` is the user.
    var paidBy: Persona?
    /// The other side of a settlement.
    var counterparty: Persona?
    /// `inflow` or `outflow`, for settlements and adjustments.
    var directionRaw: String?
    var recurringRule: RecurringRule?
    /// `ruleID|dayKey` for entries a recurring rule posted. Kept after deletion
    /// so a removed occurrence is never posted again.
    var occurrenceKey: String?
    @Relationship(deleteRule: .cascade, inverse: \SplitShare.entry) var shares: [SplitShare]
    /// The amount in another currency's minor units, when the entry was made
    /// in one. `amountMinor` is always the home-currency value.
    var foreignAmountMinor: Int?
    var foreignCurrencyCode: String?
    /// `amountMinor` is a guess until the user enters what really moved.
    var isEstimate: Bool = false
    /// An expense paid out of its trip's forex balance.
    var fromForex: Bool = false
    /// For a forex convert-back: what the forex sold had cost.
    var forexBookMinor: Int?

    init(kind: EntryKind, amountMinor: Int, dayKey: Int, title: String = "") {
        self.id = UUID()
        let now = SyncStamp.rounded(.now)
        self.createdAt = now
        self.updatedAt = now
        self.kindRaw = kind.rawValue
        self.amountMinor = amountMinor
        self.dayKey = dayKey
        self.title = title
        self.note = ""
        self.shares = []
    }

    var kind: EntryKind { EntryKind(rawValue: kindRaw) ?? .expense }
    var direction: FlowDirection? { directionRaw.flatMap(FlowDirection.init(rawValue:)) }
    var day: DayKey { DayKey(dayKey) }
    var liveShares: [SplitShare] { shares.filter(\.isLive).sorted { $0.sortOrder < $1.sortOrder } }
    var isSplit: Bool { !liveShares.isEmpty }
}

@Model
final class SplitShare: SyncedModel {
    @Attribute(.unique) var id: UUID
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?
    /// False while this row has a change the server hasn't taken yet.
    var isSynced: Bool = false

    var entry: LedgerEntry?
    /// True for the user's own share; then `persona` is `nil`.
    var isMine: Bool
    var persona: Persona?
    var amountMinor: Int
    var sortOrder: Int

    init(persona: Persona?, amountMinor: Int, sortOrder: Int) {
        self.id = UUID()
        let now = SyncStamp.rounded(.now)
        self.createdAt = now
        self.updatedAt = now
        self.isMine = persona == nil
        self.persona = persona
        self.amountMinor = amountMinor
        self.sortOrder = sortOrder
    }
}

// MARK: - Live-row predicates

// Every @Query and fetch goes through one of these so soft-deleted rows can't
// leak into a screen.

extension Profile {
    static var live: Predicate<Profile> { #Predicate { $0.deletedAt == nil } }
}

extension SpendCategory {
    static var live: Predicate<SpendCategory> { #Predicate { $0.deletedAt == nil } }
}

extension Persona {
    static var live: Predicate<Persona> { #Predicate { $0.deletedAt == nil } }
}

extension CreditCard {
    static var live: Predicate<CreditCard> { #Predicate { $0.deletedAt == nil } }
}

extension Trip {
    static var live: Predicate<Trip> { #Predicate { $0.deletedAt == nil } }
}

extension RecurringRule {
    static var live: Predicate<RecurringRule> { #Predicate { $0.deletedAt == nil } }
}

extension LedgerEntry {
    static var live: Predicate<LedgerEntry> { #Predicate { $0.deletedAt == nil } }
}

// MARK: - Snapshots for FiniCore

extension LedgerEntry {
    /// A stand-in id for a share whose persona row is missing, so it is never
    /// mistaken for the user's own share.
    private static let orphanPersonaID = UUID(uuidString: "00000000-0000-0000-0000-00000000DEAD")!

    var snapshot: EntrySnapshot {
        EntrySnapshot(
            id: id,
            kind: kind,
            amount: amountMinor,
            day: day,
            categoryID: category?.id,
            cardID: card?.id,
            tripID: trip?.id,
            paidByPersonaID: paidBy?.id,
            counterpartyID: counterparty?.id,
            direction: direction,
            ruleID: recurringRule?.id,
            shares: liveShares.map {
                Share(
                    personaID: $0.isMine ? nil : ($0.persona?.id ?? LedgerEntry.orphanPersonaID),
                    amount: $0.amountMinor
                )
            },
            fromForex: fromForex,
            foreignAmount: foreignAmountMinor,
            forexBook: forexBookMinor
        )
    }
}

extension RecurringRule {
    var snapshot: RuleSnapshot {
        RuleSnapshot(
            id: id, kind: kind, amount: amountMinor, recurrence: recurrence,
            isPaused: isPaused, cardID: card?.id, categoryID: category?.id
        )
    }
}

extension CreditCard {
    var snapshot: CardSnapshot {
        CardSnapshot(
            id: id, limit: limitMinor, billingDay: billingDay, dueDay: dueDay,
            openingOwed: openingOwedMinor, openingStatement: openingStatementMinor,
            openingDay: DayKey(openingDayKey)
        )
    }
}

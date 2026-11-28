import Foundation

/// A plain copy of a credit card for calculations.
public struct CardSnapshot: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var limit: Int?
    /// Day of the month a new billing cycle starts.
    public var billingDay: Int
    /// Day of the month the bill must be paid by.
    public var dueDay: Int
    /// What was owed when the card was added to fini.
    public var openingOwed: Int
    /// The part of `openingOwed` that had already been billed.
    public var openingStatement: Int
    public var openingDay: DayKey

    public init(
        id: UUID = UUID(),
        limit: Int? = nil,
        billingDay: Int,
        dueDay: Int,
        openingOwed: Int = 0,
        openingStatement: Int = 0,
        openingDay: DayKey
    ) {
        self.id = id
        self.limit = limit
        self.billingDay = billingDay
        self.dueDay = dueDay
        self.openingOwed = openingOwed
        self.openingStatement = openingStatement
        self.openingDay = openingDay
    }
}

public struct CardStatus: Equatable, Sendable {
    /// Total owed on the card today.
    public var owed: Int
    /// Limit minus owed, when a limit is set.
    public var available: Int?
    /// First day of the current billing cycle.
    public var cycleStart: DayKey
    public var nextCycleStart: DayKey
    public var daysUntilNextCycle: Int
    /// Charged to the card since the cycle started.
    public var spentThisCycle: Int
    /// What was billed when the current cycle started.
    public var statementAmount: Int
    public var paidSinceStatement: Int
    /// Statement amount still unpaid.
    public var remainingToPay: Int
    public var dueDate: DayKey
    /// Negative once the due date has passed.
    public var daysUntilDue: Int

    public var isOverdue: Bool { remainingToPay > 0 && daysUntilDue < 0 }
}

public enum CardCycle {
    /// The most recent billing day on or before `day`.
    public static func cycleStart(onOrBefore day: DayKey, billingDay: Int) -> DayKey {
        let thisMonth = DayKey(year: day.year, month: day.month, day: billingDay)
        if thisMonth <= day { return thisMonth }
        return day.startOfMonth.adding(months: -1, anchorDay: billingDay)
    }

    /// The first billing day after `day`.
    public static func nextCycleStart(after day: DayKey, billingDay: Int) -> DayKey {
        let start = cycleStart(onOrBefore: day, billingDay: billingDay)
        return start.startOfMonth.adding(months: 1, anchorDay: billingDay)
    }

    /// The first due day strictly after a cycle start.
    public static func dueDate(forCycleStart start: DayKey, dueDay: Int) -> DayKey {
        let sameMonth = DayKey(year: start.year, month: start.month, day: dueDay)
        if sameMonth > start { return sameMonth }
        return start.startOfMonth.adding(months: 1, anchorDay: dueDay)
    }

    public static func status(card: CardSnapshot, entries: [EntrySnapshot], today: DayKey) -> CardStatus {
        let start = cycleStart(onOrBefore: today, billingDay: card.billingDay)
        let next = nextCycleStart(after: today, billingDay: card.billingDay)

        var owed = card.openingOwed
        var owedBeforeCycle = card.openingOwed
        var spentThisCycle = 0
        var paidSinceStatement = 0

        for entry in entries where entry.day <= today {
            let delta = entry.cardDelta(for: card.id)
            guard delta != 0 else { continue }
            owed += delta
            if entry.day < start {
                owedBeforeCycle += delta
            } else if delta > 0 {
                spentThisCycle += delta
            } else {
                paidSinceStatement += -delta
            }
        }

        // A card added during the current cycle has no history to work the
        // statement out from, so it uses the billed amount given at setup.
        let statementAmount = start <= card.openingDay
            ? card.openingStatement
            : max(0, owedBeforeCycle)
        let due = dueDate(forCycleStart: start, dueDay: card.dueDay)

        return CardStatus(
            owed: owed,
            available: card.limit.map { $0 - owed },
            cycleStart: start,
            nextCycleStart: next,
            daysUntilNextCycle: today.days(until: next),
            spentThisCycle: spentThisCycle,
            statementAmount: statementAmount,
            paidSinceStatement: paidSinceStatement,
            remainingToPay: max(0, statementAmount - paidSinceStatement),
            dueDate: due,
            daysUntilDue: today.days(until: due)
        )
    }
}

import Foundation

/// A plain copy of a recurring rule for calculations.
public struct RuleSnapshot: Identifiable, Hashable, Sendable {
    public var id: UUID
    /// `.income` or `.expense`.
    public var kind: EntryKind
    public var amount: Int
    public var recurrence: Recurrence
    public var isPaused: Bool
    public var cardID: UUID?
    public var categoryID: UUID?

    public init(
        id: UUID = UUID(),
        kind: EntryKind,
        amount: Int,
        recurrence: Recurrence,
        isPaused: Bool = false,
        cardID: UUID? = nil,
        categoryID: UUID? = nil
    ) {
        self.id = id
        self.kind = kind
        self.amount = amount
        self.recurrence = recurrence
        self.isPaused = isPaused
        self.cardID = cardID
        self.categoryID = categoryID
    }
}

public struct BudgetInput: Sendable {
    public var openingBalance: Int
    public var cycleStartDay: Int
    public var today: DayKey
    public var entries: [EntrySnapshot]
    public var rules: [RuleSnapshot]
    public var cards: [CardSnapshot]
    /// Personas whose balances count. Deleted personas are left out.
    public var personaIDs: Set<UUID>

    public init(
        openingBalance: Int,
        cycleStartDay: Int = 1,
        today: DayKey,
        entries: [EntrySnapshot] = [],
        rules: [RuleSnapshot] = [],
        cards: [CardSnapshot] = [],
        personaIDs: Set<UUID> = []
    ) {
        self.openingBalance = openingBalance
        self.cycleStartDay = cycleStartDay
        self.today = today
        self.entries = entries
        self.rules = rules
        self.cards = cards
        self.personaIDs = personaIDs
    }
}

public struct BudgetSummary: Equatable, Sendable {
    public var cycle: Cycle
    /// Cash in the bank today.
    public var bankBalance: Int
    /// Total owed across all cards today.
    public var cardOwed: Int
    /// Sum of what personas owe the user.
    public var owedToMe: Int
    /// Sum of what the user owes personas.
    public var iOwe: Int
    /// Income still to arrive before the cycle ends.
    public var incomeExpected: Int
    /// Bills and planned spend still to come before the cycle ends.
    public var billsAhead: Int
    /// The headline: bank − cards + people + income expected − bills ahead.
    public var left: Int
    public var daysRemaining: Int
    /// `left` spread over the remaining days (never negative).
    public var dailyAllowance: Int
    /// The user's share of all expenses this cycle, up to today.
    public var spentThisCycle: Int
    public var spentToday: Int
    /// Income received this cycle, up to today.
    public var incomeThisCycle: Int
    /// The part of `spentThisCycle` that came from recurring rules.
    public var recurringThisCycle: Int
    /// The user's share of this cycle's expenses by category (`nil` = uncategorised).
    public var spendByCategory: [UUID?: Int]
    /// What the forex currently held on trips cost. Shown for information;
    /// it is kept separate and is not part of `left`.
    public var forexHeld: Int

    public var peopleNet: Int { owedToMe - iOwe }
}

public enum BudgetEngine {
    public static func summary(_ input: BudgetInput) -> BudgetSummary {
        let today = input.today
        let cycle = CycleCalendar.cycle(containing: today, startDay: input.cycleStartDay)
        let cardIDs = input.cards.map(\.id)

        var bank = input.openingBalance
        var cardOwed = input.cards.reduce(0) { $0 + $1.openingOwed }
        var personaBalances: [UUID: Int] = [:]
        var incomeExpected = 0
        var billsAhead = 0
        var spentThisCycle = 0
        var spentToday = 0
        var incomeThisCycle = 0
        var recurringThisCycle = 0
        var spendByCategory: [UUID?: Int] = [:]
        var forexHeld = 0
        var postedOccurrences = Set<String>()

        for entry in input.entries {
            if let ruleID = entry.ruleID {
                postedOccurrences.insert(occurrenceKey(ruleID, entry.day))
            }

            if entry.day <= today {
                bank += entry.bankDelta
                forexHeld += Forex.bookDelta(entry)
                for card in cardIDs { cardOwed += entry.cardDelta(for: card) }
                for persona in entry.involvedPersonaIDs where input.personaIDs.contains(persona) {
                    personaBalances[persona, default: 0] += entry.personaDelta(for: persona)
                }
                if cycle.contains(entry.day) {
                    let share = entry.myShare
                    if share != 0 {
                        spentThisCycle += share
                        spendByCategory[entry.categoryID, default: 0] += share
                        if entry.ruleID != nil { recurringThisCycle += share }
                        if entry.day == today { spentToday += share }
                    }
                    if entry.kind == .income { incomeThisCycle += entry.amount }
                }
            } else if entry.day <= cycle.end {
                // Dated later in this cycle: it hasn't happened yet, so it
                // counts as expected rather than as cash or debt.
                let net = netDelta(entry, cardIDs: cardIDs, personaIDs: input.personaIDs)
                if net >= 0 { incomeExpected += net } else { billsAhead += -net }
            }
        }

        // Recurring occurrences that are still to come this cycle.
        if today < cycle.end {
            let from = today.adding(days: 1)
            for rule in input.rules where !rule.isPaused {
                for day in rule.recurrence.occurrences(from: from, through: cycle.end)
                where !postedOccurrences.contains(occurrenceKey(rule.id, day)) {
                    if rule.kind == .income {
                        incomeExpected += rule.amount
                    } else {
                        billsAhead += rule.amount
                    }
                }
            }
        }

        let owedToMe = personaBalances.values.filter { $0 > 0 }.reduce(0, +)
        let iOwe = -personaBalances.values.filter { $0 < 0 }.reduce(0, +)
        let left = bank - cardOwed + owedToMe - iOwe + incomeExpected - billsAhead
        let daysRemaining = cycle.daysRemaining(from: today)

        return BudgetSummary(
            cycle: cycle,
            bankBalance: bank,
            cardOwed: cardOwed,
            owedToMe: owedToMe,
            iOwe: iOwe,
            incomeExpected: incomeExpected,
            billsAhead: billsAhead,
            left: left,
            daysRemaining: daysRemaining,
            dailyAllowance: daysRemaining > 0 ? max(left, 0) / daysRemaining : 0,
            spentThisCycle: spentThisCycle,
            spentToday: spentToday,
            incomeThisCycle: incomeThisCycle,
            recurringThisCycle: recurringThisCycle,
            spendByCategory: spendByCategory,
            forexHeld: forexHeld
        )
    }

    /// What one entry does to the headline once it has happened.
    static func netDelta(_ entry: EntrySnapshot, cardIDs: [UUID], personaIDs: Set<UUID>) -> Int {
        var net = entry.bankDelta
        for card in cardIDs { net -= entry.cardDelta(for: card) }
        for persona in entry.involvedPersonaIDs where personaIDs.contains(persona) {
            net += entry.personaDelta(for: persona)
        }
        return net
    }

    /// The idempotency key for one occurrence of a recurring rule.
    public static func occurrenceKey(_ ruleID: UUID, _ day: DayKey) -> String {
        "\(ruleID.uuidString)|\(day.value)"
    }
}

public struct TripSummary: Equatable, Sendable {
    /// Everything spent on the trip, by anyone.
    public var total: Int
    /// The user's own share of that.
    public var myShare: Int
    /// What the user paid out of pocket (bank or card).
    public var paidByMe: Int
    /// What each persona paid.
    public var paidByPersona: [UUID: Int]
    /// Total spend by category (`nil` = uncategorised).
    public var byCategory: [UUID?: Int]
    public var byDay: [DayKey: Int]
    /// From this trip alone: what each persona owes the user (negative = user owes them).
    public var balances: [UUID: Int]
}

public enum TripSummarizer {
    /// `entries` must already be limited to one trip.
    public static func summary(entries: [EntrySnapshot]) -> TripSummary {
        var summary = TripSummary(
            total: 0, myShare: 0, paidByMe: 0, paidByPersona: [:], byCategory: [:], byDay: [:], balances: [:]
        )
        for entry in entries where entry.kind == .expense {
            summary.total += entry.amount
            summary.myShare += entry.myShare
            summary.byCategory[entry.categoryID, default: 0] += entry.amount
            summary.byDay[entry.day, default: 0] += entry.amount
            if let payer = entry.paidByPersonaID {
                summary.paidByPersona[payer, default: 0] += entry.amount
            } else {
                summary.paidByMe += entry.amount
            }
        }
        summary.balances = Ledger.personaBalances(entries: entries)
        return summary
    }
}

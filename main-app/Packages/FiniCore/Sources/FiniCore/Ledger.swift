import Foundation

public enum EntryKind: String, Codable, Sendable, CaseIterable {
    case expense, income, cardPayment, settlement, adjustment
    /// Money moving between the bank and a trip's forex balance.
    /// `.outflow` buys forex; `.inflow` converts it back.
    case forex
}

/// Which way money moves for settlements and adjustments.
public enum FlowDirection: String, Codable, Sendable {
    case inflow, outflow
}

/// One participant's part of a split expense. `personaID == nil` is the user.
public struct Share: Hashable, Sendable {
    public var personaID: UUID?
    public var amount: Int

    public init(personaID: UUID?, amount: Int) {
        self.personaID = personaID
        self.amount = amount
    }
}

/// A plain copy of a ledger entry, detached from storage, for calculations.
public struct EntrySnapshot: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var kind: EntryKind
    /// Always positive; `kind` and `direction` decide what it does.
    public var amount: Int
    public var day: DayKey
    public var categoryID: UUID?
    /// For an expense: the card it was charged to (`nil` = bank). For a card payment: the card paid.
    public var cardID: UUID?
    public var tripID: UUID?
    /// Who paid an expense. `nil` = the user.
    public var paidByPersonaID: UUID?
    /// The other side of a settlement.
    public var counterpartyID: UUID?
    public var direction: FlowDirection?
    /// Set when a recurring rule posted this entry.
    public var ruleID: UUID?
    public var shares: [Share]
    /// An expense paid out of its trip's forex balance, not the bank or a card.
    public var fromForex: Bool
    /// The amount in the foreign currency's own minor units, when there is one.
    /// `amount` is always the home-currency value.
    public var foreignAmount: Int?
    /// For a convert-back: what the forex being sold had cost, in home currency.
    public var forexBook: Int?

    public init(
        id: UUID = UUID(),
        kind: EntryKind,
        amount: Int,
        day: DayKey,
        categoryID: UUID? = nil,
        cardID: UUID? = nil,
        tripID: UUID? = nil,
        paidByPersonaID: UUID? = nil,
        counterpartyID: UUID? = nil,
        direction: FlowDirection? = nil,
        ruleID: UUID? = nil,
        shares: [Share] = [],
        fromForex: Bool = false,
        foreignAmount: Int? = nil,
        forexBook: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.amount = amount
        self.day = day
        self.categoryID = categoryID
        self.cardID = cardID
        self.tripID = tripID
        self.paidByPersonaID = paidByPersonaID
        self.counterpartyID = counterpartyID
        self.direction = direction
        self.ruleID = ruleID
        self.shares = shares
        self.fromForex = fromForex
        self.foreignAmount = foreignAmount
        self.forexBook = forexBook
    }
}

extension EntrySnapshot {
    public var isPaidByMe: Bool { paidByPersonaID == nil }

    /// What an expense costs the user: the whole amount when it isn't split,
    /// otherwise the user's own share. Zero for every other kind.
    public var myShare: Int {
        guard kind == .expense else { return 0 }
        if shares.isEmpty { return amount }
        return shares.filter { $0.personaID == nil }.reduce(0) { $0 + $1.amount }
    }

    /// Change to the bank balance.
    public var bankDelta: Int {
        switch kind {
        case .expense:
            // Forex was already paid for when it was bought.
            return (isPaidByMe && cardID == nil && !fromForex) ? -amount : 0
        case .income:
            return amount
        case .cardPayment:
            return -amount
        case .settlement, .adjustment, .forex:
            return direction == .inflow ? amount : -amount
        }
    }

    /// Change to the amount owed on `card`.
    public func cardDelta(for card: UUID) -> Int {
        guard cardID == card else { return 0 }
        switch kind {
        case .expense: return (isPaidByMe && !fromForex) ? amount : 0
        case .cardPayment: return -amount
        default: return 0
        }
    }

    /// Change to what `persona` owes the user (negative = the user owes them more).
    public func personaDelta(for persona: UUID) -> Int {
        switch kind {
        case .expense:
            if isPaidByMe {
                return shares.filter { $0.personaID == persona }.reduce(0) { $0 + $1.amount }
            }
            return paidByPersonaID == persona ? -myShare : 0
        case .settlement:
            guard counterpartyID == persona else { return 0 }
            return direction == .inflow ? -amount : amount
        default:
            return 0
        }
    }

    /// Every persona this entry touches.
    public var involvedPersonaIDs: Set<UUID> {
        var ids = Set(shares.compactMap(\.personaID))
        if let paidByPersonaID { ids.insert(paidByPersonaID) }
        if let counterpartyID { ids.insert(counterpartyID) }
        return ids
    }
}

public enum Ledger {
    /// Opening balance plus every entry up to and including `through`.
    public static func bankBalance(opening: Int, entries: [EntrySnapshot], through: DayKey) -> Int {
        entries.reduce(opening) { $1.day <= through ? $0 + $1.bankDelta : $0 }
    }

    /// Amount owed on a card up to and including `through`.
    public static func cardOwed(cardID: UUID, opening: Int, entries: [EntrySnapshot], through: DayKey) -> Int {
        entries.reduce(opening) { $1.day <= through ? $0 + $1.cardDelta(for: cardID) : $0 }
    }

    /// What each persona owes the user (positive) or is owed by the user (negative).
    public static func personaBalances(entries: [EntrySnapshot], through: DayKey? = nil) -> [UUID: Int] {
        var result: [UUID: Int] = [:]
        for entry in entries {
            if let through, entry.day > through { continue }
            for persona in entry.involvedPersonaIDs {
                result[persona, default: 0] += entry.personaDelta(for: persona)
            }
        }
        return result
    }

    /// The user's own spend (their share of expenses) between two days, inclusive.
    public static func mySpend(entries: [EntrySnapshot], from: DayKey, through: DayKey) -> Int {
        entries.reduce(0) { ($1.day >= from && $1.day <= through) ? $0 + $1.myShare : $0 }
    }
}

public enum SplitCalculator {
    /// Divides `total` evenly. Leftover minor units go to the payer first, then
    /// down the list, so 100 split three ways is 34, 33, 33.
    /// A `nil` participant or payer is the user.
    public static func equal(total: Int, participants: [UUID?], payer: UUID?) -> [Share] {
        guard !participants.isEmpty, total >= 0 else { return [] }
        let count = participants.count
        let base = total / count
        var remainder = total % count

        var order = Array(participants.indices)
        if let payerIndex = participants.firstIndex(where: { $0 == payer }) {
            order.removeAll { $0 == payerIndex }
            order.insert(payerIndex, at: 0)
        }

        var amounts = Array(repeating: base, count: count)
        for index in order where remainder > 0 {
            amounts[index] += 1
            remainder -= 1
        }
        return zip(participants, amounts).map { Share(personaID: $0, amount: $1) }
    }

    /// What is still to be assigned (negative when shares add up to too much).
    public static func unassigned(total: Int, shares: [Share]) -> Int {
        total - shares.reduce(0) { $0 + $1.amount }
    }

    /// Shares are valid when none is negative and they add up to the total exactly.
    public static func isValid(total: Int, shares: [Share]) -> Bool {
        !shares.isEmpty && shares.allSatisfy { $0.amount >= 0 } && unassigned(total: total, shares: shares) == 0
    }

    /// Scales shares in proportion so they add up to `newTotal` exactly.
    /// Used when the total changes (an estimate is confirmed) or when shares
    /// typed in one currency are stored in another. Rounding leftovers go to
    /// the user's own share if there is one, otherwise to the first share.
    public static func rescale(_ shares: [Share], to newTotal: Int) -> [Share] {
        let oldTotal = shares.reduce(0) { $0 + $1.amount }
        guard !shares.isEmpty, oldTotal > 0, newTotal >= 0 else { return shares }
        var result = shares.map { share -> Share in
            Share(personaID: share.personaID, amount: (share.amount * newTotal + oldTotal / 2) / oldTotal)
        }
        let drift = newTotal - result.reduce(0) { $0 + $1.amount }
        if drift != 0 {
            let index = result.firstIndex { $0.personaID == nil } ?? 0
            result[index].amount += drift
        }
        return result
    }
}

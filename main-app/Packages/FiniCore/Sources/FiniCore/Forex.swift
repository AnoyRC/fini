import Foundation

/// Where one trip's forex stands.
///
/// Forex is kept apart from the main budget: buying it takes rupees out of the
/// bank, and from then on it is its own balance. Amounts ending in "foreign"
/// are in the foreign currency's minor units; the rest are home currency.
/// Nothing here multiplies by an exchange rate that came from outside: every
/// figure is built from amounts the user typed, so charges are already inside.
public struct ForexStatus: Equatable, Sendable {
    /// Foreign currency bought in total.
    public var boughtForeign: Int
    /// What all those purchases cost.
    public var cost: Int
    /// Foreign currency spent on trip expenses.
    public var spentForeign: Int
    /// Foreign currency converted back.
    public var convertedForeign: Int
    /// Home currency received from converting back.
    public var received: Int
    /// Foreign currency still in hand.
    public var balanceForeign: Int
    /// What the forex still in hand cost.
    public var bookValue: Int

    public init(
        boughtForeign: Int = 0, cost: Int = 0, spentForeign: Int = 0, convertedForeign: Int = 0,
        received: Int = 0, balanceForeign: Int = 0, bookValue: Int = 0
    ) {
        self.boughtForeign = boughtForeign
        self.cost = cost
        self.spentForeign = spentForeign
        self.convertedForeign = convertedForeign
        self.received = received
        self.balanceForeign = balanceForeign
        self.bookValue = bookValue
    }

    public var hasActivity: Bool { boughtForeign > 0 || spentForeign > 0 || convertedForeign > 0 }
}

public enum Forex {
    /// The forex position from one trip's entries. The result does not depend
    /// on the order of the entries: each one carries its own fixed amounts.
    public static func status(entries: [EntrySnapshot], through: DayKey? = nil) -> ForexStatus {
        var status = ForexStatus()
        for entry in entries {
            if let through, entry.day > through { continue }
            let foreign = entry.foreignAmount ?? 0
            switch entry.kind {
            case .forex where entry.direction == .inflow:
                status.convertedForeign += foreign
                status.received += entry.amount
                status.balanceForeign -= foreign
                status.bookValue -= entry.forexBook ?? 0
            case .forex:
                status.boughtForeign += foreign
                status.cost += entry.amount
                status.balanceForeign += foreign
                status.bookValue += entry.amount
            case .expense where entry.fromForex:
                status.spentForeign += foreign
                status.balanceForeign -= foreign
                status.bookValue -= entry.amount
            default:
                break
            }
        }
        return status
    }

    /// The home-currency cost of `foreign` units taken out of a balance.
    /// Taking the whole balance takes the whole remaining cost, so nothing is
    /// left behind by rounding.
    public static func bookValue(of foreign: Int, balanceForeign: Int, bookValue: Int) -> Int {
        guard foreign > 0, balanceForeign > 0, bookValue > 0 else { return 0 }
        if foreign >= balanceForeign { return bookValue }
        return (foreign * bookValue + balanceForeign / 2) / balanceForeign
    }

    /// What every entry does to the total cost of forex in hand.
    static func bookDelta(_ entry: EntrySnapshot) -> Int {
        switch entry.kind {
        case .forex where entry.direction == .inflow: return -(entry.forexBook ?? 0)
        case .forex: return entry.amount
        case .expense where entry.fromForex: return -entry.amount
        default: return 0
        }
    }
}

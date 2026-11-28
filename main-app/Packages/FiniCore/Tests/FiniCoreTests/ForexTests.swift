import Foundation
import Testing
@testable import FiniCore

/// Whole rupees to paise.
private func rs(_ rupees: Int) -> Int { rupees * 100 }
/// Whole dollars to cents.
private func usd(_ dollars: Int) -> Int { dollars * 100 }

@Suite struct ForexTests {
    let day = DayKey(20_261_201)
    let trip = UUID()

    private func buy(_ dollars: Int, for rupees: Int, on day: DayKey? = nil) -> EntrySnapshot {
        EntrySnapshot(
            kind: .forex, amount: rs(rupees), day: day ?? self.day, tripID: trip,
            direction: .outflow, foreignAmount: usd(dollars)
        )
    }

    /// An expense paid from forex, valued at what that forex cost.
    private func spend(_ cents: Int, from status: ForexStatus, shares: [Share] = []) -> EntrySnapshot {
        let value = Forex.bookValue(of: cents, balanceForeign: status.balanceForeign, bookValue: status.bookValue)
        return EntrySnapshot(
            kind: .expense, amount: value, day: day, tripID: trip, shares: shares,
            fromForex: true, foreignAmount: cents
        )
    }

    private func convertBack(_ cents: Int, for rupees: Int, from status: ForexStatus) -> EntrySnapshot {
        EntrySnapshot(
            kind: .forex, amount: rs(rupees), day: day, tripID: trip, direction: .inflow,
            foreignAmount: cents,
            forexBook: Forex.bookValue(of: cents, balanceForeign: status.balanceForeign, bookValue: status.bookValue)
        )
    }

    private func summary(_ entries: [EntrySnapshot], personas: Set<UUID> = []) -> BudgetSummary {
        BudgetEngine.summary(BudgetInput(openingBalance: rs(50_000), today: day, entries: entries, personaIDs: personas))
    }

    @Test func buyingForexTakesItOutOfTheBudget() {
        let entries = [buy(500, for: 42_000)]
        let status = Forex.status(entries: entries)
        #expect(status.boughtForeign == usd(500))
        #expect(status.cost == rs(42_000))
        #expect(status.balanceForeign == usd(500))
        #expect(status.bookValue == rs(42_000))

        let s = summary(entries)
        #expect(s.bankBalance == rs(8_000))
        #expect(s.left == rs(8_000))
        #expect(s.forexHeld == rs(42_000))
        #expect(s.spentThisCycle == 0)
    }

    @Test func spendingForexDoesNotTouchTheBudgetAgain() {
        var entries = [buy(500, for: 42_000)]
        let expense = spend(usd(30), from: Forex.status(entries: entries))
        #expect(expense.amount == rs(2_520)) // 30 of 500 dollars that cost 42,000
        #expect(expense.bankDelta == 0)
        entries.append(expense)

        let status = Forex.status(entries: entries)
        #expect(status.spentForeign == usd(30))
        #expect(status.balanceForeign == usd(470))
        #expect(status.bookValue == rs(39_480))

        let s = summary(entries)
        #expect(s.bankBalance == rs(8_000))
        #expect(s.left == rs(8_000))
        #expect(s.forexHeld == rs(39_480))
        // It still shows up as spending, so the trip and category totals are right.
        #expect(s.spentThisCycle == rs(2_520))
    }

    @Test func aSplitForexExpenseIsOwedBackInRupees() {
        let anu = UUID()
        let bo = UUID()
        var entries = [buy(500, for: 42_000)]
        let shares = SplitCalculator.equal(total: rs(2_520), participants: [nil, anu, bo], payer: nil)
        entries.append(spend(usd(30), from: Forex.status(entries: entries), shares: shares))

        let s = summary(entries, personas: [anu, bo])
        #expect(s.owedToMe == rs(1_680))
        #expect(s.left == rs(8_000) + rs(1_680))
        #expect(s.spentThisCycle == rs(840))
    }

    @Test func spendingTheLotLeavesNothingBehind() {
        var entries = [buy(500, for: 42_000), buy(100, for: 8_600)]
        var status = Forex.status(entries: entries)
        #expect(status.balanceForeign == usd(600))
        #expect(status.bookValue == rs(50_600))

        // Awkward amounts that don't divide evenly.
        for cents in [1_777, 333, 9_999, 12_345] {
            entries.append(spend(cents, from: status))
            status = Forex.status(entries: entries)
        }
        #expect(status.balanceForeign > 0)
        #expect(status.bookValue > 0)

        entries.append(spend(status.balanceForeign, from: status))
        status = Forex.status(entries: entries)
        #expect(status.balanceForeign == 0)
        #expect(status.bookValue == 0)
        #expect(status.spentForeign == usd(600))
        // Every rupee paid for the forex ended up on an expense.
        #expect(entries.filter { $0.kind == .expense }.reduce(0) { $0 + $1.amount } == rs(50_600))
    }

    @Test func convertingBackPutsRupeesInTheBank() {
        var entries = [buy(500, for: 42_000)]
        entries.append(spend(usd(30), from: Forex.status(entries: entries)))
        let back = convertBack(usd(470), for: 38_900, from: Forex.status(entries: entries))
        #expect(back.forexBook == rs(39_480))
        entries.append(back)

        let status = Forex.status(entries: entries)
        #expect(status.balanceForeign == 0)
        #expect(status.bookValue == 0)
        #expect(status.convertedForeign == usd(470))
        #expect(status.received == rs(38_900))

        let s = summary(entries)
        #expect(s.bankBalance == rs(50_000 - 42_000 + 38_900))
        #expect(s.left == rs(46_900))
        #expect(s.forexHeld == 0)
        // What the round trip cost: sold for less than it was bought for.
        #expect((back.forexBook ?? 0) - back.amount == rs(580))
    }

    @Test func convertingPartBackKeepsTheRestAtCost() {
        var entries = [buy(500, for: 42_000)]
        let back = convertBack(usd(100), for: 8_250, from: Forex.status(entries: entries))
        #expect(back.forexBook == rs(8_400))
        entries.append(back)
        let status = Forex.status(entries: entries)
        #expect(status.balanceForeign == usd(400))
        #expect(status.bookValue == rs(33_600))
    }

    @Test func theOrderOfEntriesDoesNotMatter() {
        var entries = [buy(500, for: 42_000)]
        entries.append(spend(usd(30), from: Forex.status(entries: entries)))
        entries.append(buy(100, for: 8_600))
        entries.append(spend(usd(45), from: Forex.status(entries: entries)))
        entries.append(convertBack(usd(100), for: 8_300, from: Forex.status(entries: entries)))

        let expected = Forex.status(entries: entries)
        #expect(Forex.status(entries: entries.reversed()) == expected)
        #expect(Forex.status(entries: [entries[3], entries[0], entries[4], entries[2], entries[1]]) == expected)
    }

    @Test func statusRespectsTheCutoffDay() {
        let entries = [buy(500, for: 42_000), buy(100, for: 8_600, on: DayKey(20_261_210))]
        #expect(Forex.status(entries: entries, through: day).balanceForeign == usd(500))
        #expect(Forex.status(entries: entries, through: DayKey(20_261_210)).balanceForeign == usd(600))
    }

    @Test func aForexExpenseNeverTouchesBankOrCard() {
        let card = UUID()
        let e = EntrySnapshot(
            kind: .expense, amount: rs(2_520), day: day, cardID: card, tripID: trip,
            fromForex: true, foreignAmount: usd(30)
        )
        #expect(e.bankDelta == 0)
        #expect(e.cardDelta(for: card) == 0)
        #expect(e.myShare == rs(2_520))
    }

    @Test func bookValueEdgeCases() {
        #expect(Forex.bookValue(of: 0, balanceForeign: 100, bookValue: 8_400) == 0)
        #expect(Forex.bookValue(of: 50, balanceForeign: 0, bookValue: 0) == 0)
        #expect(Forex.bookValue(of: 100, balanceForeign: 100, bookValue: 8_401) == 8_401)
        #expect(Forex.bookValue(of: 150, balanceForeign: 100, bookValue: 8_401) == 8_401)
        #expect(Forex.bookValue(of: 1, balanceForeign: 3, bookValue: 100) == 33)
        #expect(Forex.bookValue(of: 2, balanceForeign: 3, bookValue: 100) == 67)
    }

    /// The simulator script for this feature, step by step.
    @Test func salaryAndForeignTripWalkthrough() {
        var entries: [EntrySnapshot] = []
        func check(bank: Int, left: Int, _ comment: Comment) {
            let s = summary(entries)
            #expect(s.bankBalance == rs(bank), comment)
            #expect(s.left == rs(left), comment)
        }

        // Salary posts as an estimate, then is corrected to what landed.
        entries.append(EntrySnapshot(kind: .income, amount: rs(80_000), day: day))
        check(bank: 130_000, left: 130_000, "salary estimate")
        entries[0].amount = rs(82_350)
        check(bank: 132_350, left: 132_350, "salary confirmed")

        entries.append(buy(500, for: 42_000))
        check(bank: 90_350, left: 90_350, "bought forex")

        entries.append(spend(usd(30), from: Forex.status(entries: entries)))
        check(bank: 90_350, left: 90_350, "paid 30 dollars from forex")

        // Twenty dollars on the bank card: an estimate first, then the real charge.
        entries.append(EntrySnapshot(kind: .expense, amount: rs(1_680), day: day, tripID: trip, foreignAmount: usd(20)))
        check(bank: 88_670, left: 88_670, "card spend, estimated")
        entries[entries.count - 1].amount = rs(1_752)
        check(bank: 88_598, left: 88_598, "card spend, confirmed")

        entries.append(convertBack(usd(470), for: 38_900, from: Forex.status(entries: entries)))
        check(bank: 127_498, left: 127_498, "converted the rest back")
        #expect(Forex.status(entries: entries).balanceForeign == 0)

        let tripCost = TripSummarizer.summary(entries: entries.filter { $0.tripID == trip })
        #expect(tripCost.total == rs(2_520 + 1_752))
    }
}

@Suite struct RescaleTests {
    let anu = UUID()
    let bo = UUID()

    @Test func rescalingKeepsProportionsAndTheTotal() {
        let shares = [Share(personaID: nil, amount: 300), Share(personaID: anu, amount: 300), Share(personaID: bo, amount: 300)]
        let scaled = SplitCalculator.rescale(shares, to: 1_000)
        #expect(scaled.map(\.amount) == [334, 333, 333])
        #expect(SplitCalculator.isValid(total: 1_000, shares: scaled))
    }

    @Test func rescalingConvertsBetweenCurrencies() {
        // Thirty dollars split three ways, stored as 2,520 rupees.
        let dollars = [Share(personaID: nil, amount: 1_000), Share(personaID: anu, amount: 1_000), Share(personaID: bo, amount: 1_000)]
        #expect(SplitCalculator.rescale(dollars, to: 252_000).map(\.amount) == [84_000, 84_000, 84_000])

        // An uneven split keeps its proportions.
        let uneven = [Share(personaID: nil, amount: 500), Share(personaID: anu, amount: 2_500)]
        #expect(SplitCalculator.rescale(uneven, to: 252_000).map(\.amount) == [42_000, 210_000])
    }

    @Test func leftoverGoesToMyShareOrTheFirst() {
        let noMe = [Share(personaID: anu, amount: 1), Share(personaID: bo, amount: 1), Share(personaID: UUID(), amount: 1)]
        let scaled = SplitCalculator.rescale(noMe, to: 100)
        #expect(scaled.map(\.amount) == [34, 33, 33])

        let meLast = [Share(personaID: anu, amount: 1), Share(personaID: bo, amount: 1), Share(personaID: nil, amount: 1)]
        #expect(SplitCalculator.rescale(meLast, to: 100).map(\.amount) == [33, 33, 34])
    }

    @Test func rescalingAlwaysAddsUp() {
        for total in [1, 7, 99, 100, 12_345, 252_000] {
            let shares = [Share(personaID: nil, amount: 137), Share(personaID: anu, amount: 411), Share(personaID: bo, amount: 59)]
            #expect(SplitCalculator.rescale(shares, to: total).reduce(0) { $0 + $1.amount } == total)
        }
    }

    @Test func nothingToScaleIsLeftAlone() {
        #expect(SplitCalculator.rescale([], to: 100).isEmpty)
        let zeros = [Share(personaID: nil, amount: 0)]
        #expect(SplitCalculator.rescale(zeros, to: 100) == zeros)
    }
}

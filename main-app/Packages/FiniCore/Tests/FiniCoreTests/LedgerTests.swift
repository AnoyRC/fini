import Foundation
import Testing
@testable import FiniCore

@Suite struct LedgerTests {
    let day = DayKey(20_261_128)
    let card = UUID()
    let anu = UUID()
    let bo = UUID()

    // One test per row of the effects table.

    @Test func expensePaidFromBank() {
        let e = EntrySnapshot(kind: .expense, amount: 900, day: day, shares: [
            Share(personaID: nil, amount: 300), Share(personaID: anu, amount: 300), Share(personaID: bo, amount: 300),
        ])
        #expect(e.bankDelta == -900)
        #expect(e.cardDelta(for: card) == 0)
        #expect(e.myShare == 300)
        #expect(e.personaDelta(for: anu) == 300)
        #expect(e.personaDelta(for: bo) == 300)
    }

    @Test func expensePaidOnCard() {
        let e = EntrySnapshot(kind: .expense, amount: 1_200, day: day, cardID: card)
        #expect(e.bankDelta == 0)
        #expect(e.cardDelta(for: card) == 1_200)
        #expect(e.cardDelta(for: UUID()) == 0)
        #expect(e.myShare == 1_200)
    }

    @Test func expensePaidByPersona() {
        let e = EntrySnapshot(kind: .expense, amount: 1_500, day: day, paidByPersonaID: anu, shares: [
            Share(personaID: nil, amount: 500), Share(personaID: anu, amount: 500), Share(personaID: bo, amount: 500),
        ])
        #expect(e.bankDelta == 0)
        #expect(e.myShare == 500)
        #expect(e.personaDelta(for: anu) == -500)
        // Bo's debt is to Anu, which fini doesn't track.
        #expect(e.personaDelta(for: bo) == 0)
    }

    @Test func expensePaidByPersonaWithoutSplitIsAllMine() {
        let e = EntrySnapshot(kind: .expense, amount: 400, day: day, cardID: card, paidByPersonaID: anu)
        #expect(e.myShare == 400)
        #expect(e.personaDelta(for: anu) == -400)
        #expect(e.bankDelta == 0)
        #expect(e.cardDelta(for: card) == 0)
    }

    @Test func income() {
        let e = EntrySnapshot(kind: .income, amount: 80_000, day: day)
        #expect(e.bankDelta == 80_000)
        #expect(e.myShare == 0)
    }

    @Test func cardPayment() {
        let e = EntrySnapshot(kind: .cardPayment, amount: 1_200, day: day, cardID: card)
        #expect(e.bankDelta == -1_200)
        #expect(e.cardDelta(for: card) == -1_200)
        #expect(e.myShare == 0)
    }

    @Test func settlements() {
        let received = EntrySnapshot(kind: .settlement, amount: 300, day: day, counterpartyID: anu, direction: .inflow)
        #expect(received.bankDelta == 300)
        #expect(received.personaDelta(for: anu) == -300)
        #expect(received.personaDelta(for: bo) == 0)

        let paid = EntrySnapshot(kind: .settlement, amount: 500, day: day, counterpartyID: anu, direction: .outflow)
        #expect(paid.bankDelta == -500)
        #expect(paid.personaDelta(for: anu) == 500)
    }

    @Test func adjustments() {
        #expect(EntrySnapshot(kind: .adjustment, amount: 250, day: day, direction: .inflow).bankDelta == 250)
        #expect(EntrySnapshot(kind: .adjustment, amount: 250, day: day, direction: .outflow).bankDelta == -250)
    }

    @Test func balancesRespectTheCutoffDay() {
        let entries = [
            EntrySnapshot(kind: .income, amount: 1_000, day: DayKey(20_261_120)),
            EntrySnapshot(kind: .expense, amount: 300, day: DayKey(20_261_128)),
            EntrySnapshot(kind: .expense, amount: 200, day: DayKey(20_261_130)),
        ]
        #expect(Ledger.bankBalance(opening: 5_000, entries: entries, through: DayKey(20_261_128)) == 5_700)
        #expect(Ledger.bankBalance(opening: 5_000, entries: entries, through: DayKey(20_261_130)) == 5_500)
        #expect(Ledger.mySpend(entries: entries, from: DayKey(20_261_101), through: DayKey(20_261_128)) == 300)
    }

    @Test func personaLedgerNetsToZero() {
        let entries = [
            // I paid 900 split three ways.
            EntrySnapshot(kind: .expense, amount: 900, day: day, shares: [
                Share(personaID: nil, amount: 300), Share(personaID: anu, amount: 300), Share(personaID: bo, amount: 300),
            ]),
            // Anu paid 600 split between us.
            EntrySnapshot(kind: .expense, amount: 600, day: day, paidByPersonaID: anu, shares: [
                Share(personaID: nil, amount: 300), Share(personaID: anu, amount: 300),
            ]),
            // Bo pays me back.
            EntrySnapshot(kind: .settlement, amount: 300, day: day, counterpartyID: bo, direction: .inflow),
        ]
        let balances = Ledger.personaBalances(entries: entries)
        #expect(balances[anu] == 0)
        #expect(balances[bo] == 0)
    }

    @Test func personaLedgerBothDirections() {
        let entries = [
            EntrySnapshot(kind: .expense, amount: 1_000, day: day, paidByPersonaID: anu, shares: [
                Share(personaID: nil, amount: 600), Share(personaID: anu, amount: 400),
            ]),
            EntrySnapshot(kind: .settlement, amount: 250, day: day, counterpartyID: anu, direction: .outflow),
        ]
        #expect(Ledger.personaBalances(entries: entries)[anu] == -350)
    }
}

@Suite struct SplitTests {
    let anu = UUID()
    let bo = UUID()

    @Test func equalSplitGivesRemainderToPayerFirst() {
        let mine = SplitCalculator.equal(total: 100, participants: [nil, anu, bo], payer: nil)
        #expect(mine.map(\.amount) == [34, 33, 33])

        let anuPaid = SplitCalculator.equal(total: 100, participants: [nil, anu, bo], payer: anu)
        #expect(anuPaid.map(\.amount) == [33, 34, 33])

        let two = SplitCalculator.equal(total: 101, participants: [nil, anu, bo], payer: bo)
        #expect(two.map(\.amount) == [34, 33, 34])
    }

    @Test func equalSplitAlwaysAddsUp() {
        for total in [0, 1, 2, 7, 99, 100, 12_345] {
            for count in 1...6 {
                let people: [UUID?] = [nil] + (1..<count).map { _ in UUID() }
                let shares = SplitCalculator.equal(total: total, participants: people, payer: nil)
                #expect(shares.count == count)
                #expect(SplitCalculator.isValid(total: total, shares: shares))
                let amounts = shares.map(\.amount)
                #expect(amounts.max()! - amounts.min()! <= 1)
            }
        }
    }

    @Test func exactDivisionHasNoRemainder() {
        let shares = SplitCalculator.equal(total: 900, participants: [nil, anu, bo], payer: nil)
        #expect(shares.map(\.amount) == [300, 300, 300])
    }

    @Test func customSharesMustTotalTheAmount() {
        let short = [Share(personaID: nil, amount: 400), Share(personaID: anu, amount: 500)]
        #expect(SplitCalculator.unassigned(total: 1_000, shares: short) == 100)
        #expect(!SplitCalculator.isValid(total: 1_000, shares: short))

        let over = [Share(personaID: nil, amount: 700), Share(personaID: anu, amount: 500)]
        #expect(SplitCalculator.unassigned(total: 1_000, shares: over) == -200)
        #expect(!SplitCalculator.isValid(total: 1_000, shares: over))

        let exact = [Share(personaID: nil, amount: 250), Share(personaID: anu, amount: 750)]
        #expect(SplitCalculator.isValid(total: 1_000, shares: exact))
        #expect(!SplitCalculator.isValid(total: 1_000, shares: []))
    }

    @Test func noParticipantsGivesNoShares() {
        #expect(SplitCalculator.equal(total: 100, participants: [], payer: nil).isEmpty)
    }
}

@Suite struct TripSummaryTests {
    @Test func totalsSharesAndBalances() {
        let anu = UUID()
        let bo = UUID()
        let food = UUID()
        let d1 = DayKey(20_261_128)
        let d2 = DayKey(20_261_129)
        let entries = [
            EntrySnapshot(kind: .expense, amount: 600, day: d1, categoryID: food, shares: [
                Share(personaID: nil, amount: 200), Share(personaID: anu, amount: 200), Share(personaID: bo, amount: 200),
            ]),
            EntrySnapshot(kind: .expense, amount: 1_500, day: d2, paidByPersonaID: anu, shares: [
                Share(personaID: nil, amount: 500), Share(personaID: anu, amount: 500), Share(personaID: bo, amount: 500),
            ]),
        ]
        let summary = TripSummarizer.summary(entries: entries)
        #expect(summary.total == 2_100)
        #expect(summary.myShare == 700)
        #expect(summary.paidByMe == 600)
        #expect(summary.paidByPersona[anu] == 1_500)
        #expect(summary.byCategory[food] == 600)
        #expect(summary.byCategory[nil] == 1_500)
        #expect(summary.byDay[d1] == 600 && summary.byDay[d2] == 1_500)
        #expect(summary.balances[anu] == -300)
        #expect(summary.balances[bo] == 200)
    }
}

import FiniCore
import Foundation
import SwiftData
import Testing
@testable import Fini

private func rs(_ rupees: Int) -> Int { rupees * 100 }
private func usd(_ dollars: Int) -> Int { dollars * 100 }

@MainActor
@Suite struct VariableSalaryTests {
    let dec1 = DayKey(20_261_201)

    @Test func aVaryingRulePostsAnEstimateAndLearnsFromWhatLanded() throws {
        let bed = try TestBed()
        let store = bed.store
        let rule = store.addRule(
            title: "Salary", kind: .income, amountMinor: rs(80_000), frequency: .monthly,
            start: dec1, isVariable: true
        )
        let poster = RecurringPoster(store: store)
        #expect(poster.run(today: dec1) == 1)

        let december = try #require(store.liveEntries().first)
        #expect(december.isEstimate)
        #expect(december.amountMinor == rs(80_000))
        #expect(store.entriesToConfirm(through: dec1).map(\.id) == [december.id])
        // The estimate counts until it is confirmed.
        #expect(store.budgetSummary(today: dec1).bankBalance == rs(80_000))

        store.confirm(december, amountMinor: rs(82_350))
        #expect(!december.isEstimate)
        #expect(december.amountMinor == rs(82_350))
        #expect(store.entriesToConfirm(through: dec1).isEmpty)
        #expect(store.budgetSummary(today: dec1).bankBalance == rs(82_350))
        // Next month's guess is what landed this month.
        #expect(rule.amountMinor == rs(82_350))

        let jan1 = DayKey(20_270_101)
        #expect(poster.run(today: jan1) == 1)
        let january = try #require(store.liveEntries().first { $0.dayKey == jan1.value })
        #expect(january.isEstimate)
        #expect(january.amountMinor == rs(82_350))
        // December is untouched by January arriving.
        #expect(december.amountMinor == rs(82_350))
        #expect(!december.isEstimate)

        store.confirm(january, amountMinor: rs(81_900))
        #expect(rule.amountMinor == rs(81_900))
    }

    @Test func confirmingAnOlderMonthDoesNotOverrideANewerEstimate() throws {
        let bed = try TestBed()
        let store = bed.store
        let rule = store.addRule(
            title: "Salary", kind: .income, amountMinor: rs(80_000), frequency: .monthly,
            start: dec1, isVariable: true
        )
        let poster = RecurringPoster(store: store)
        poster.run(today: DayKey(20_270_101))
        let entries = store.liveEntries().sorted { $0.dayKey < $1.dayKey }
        #expect(entries.count == 2)

        store.confirm(entries[1], amountMinor: rs(83_000))
        #expect(rule.amountMinor == rs(83_000))
        store.confirm(entries[0], amountMinor: rs(79_500))
        #expect(rule.amountMinor == rs(83_000))
        #expect(entries[0].amountMinor == rs(79_500))
    }

    @Test func aFixedRuleIsNeverAnEstimate() throws {
        let bed = try TestBed()
        bed.store.addRule(title: "Rent", kind: .expense, amountMinor: rs(20_000), frequency: .monthly, start: dec1)
        RecurringPoster(store: bed.store).run(today: dec1)
        #expect(bed.store.liveEntries().allSatisfy { !$0.isEstimate })
        #expect(bed.store.entriesToConfirm(through: dec1).isEmpty)
    }

    @Test func confirmingASplitEstimateRescalesTheShares() throws {
        let bed = try TestBed()
        let store = bed.store
        let anu = store.addPersona(name: "Anu")
        let entry = store.addEntry(EntryDraft(
            amountMinor: rs(1_680), day: dec1, title: "Dinner",
            shares: [ShareDraft(persona: nil, amountMinor: rs(840)), ShareDraft(persona: anu, amountMinor: rs(840))],
            foreignAmountMinor: usd(20), foreignCurrencyCode: "USD", isEstimate: true
        ))
        store.confirm(entry, amountMinor: rs(1_752))

        #expect(entry.amountMinor == rs(1_752))
        #expect(entry.liveShares.map(\.amountMinor) == [rs(876), rs(876)])
        #expect(entry.liveShares.reduce(0) { $0 + $1.amountMinor } == rs(1_752))
        #expect(entry.snapshot.personaDelta(for: anu.id) == rs(876))
        // The foreign amount is what was typed; confirming doesn't change it.
        #expect(entry.foreignAmountMinor == usd(20))
    }

    @Test func editingKeepsTheEstimateFlagAndForeignAmount() throws {
        let bed = try TestBed()
        let store = bed.store
        let entry = store.addEntry(EntryDraft(
            amountMinor: rs(1_680), day: dec1, title: "Taxi",
            foreignAmountMinor: usd(20), foreignCurrencyCode: "USD", isEstimate: true
        ))
        // An ordinary edit: read the draft, change the title, save.
        var draft = store.draft(from: entry)
        draft.title = "Airport taxi"
        store.updateEntry(entry, with: draft)

        #expect(entry.title == "Airport taxi")
        #expect(entry.isEstimate)
        #expect(entry.foreignAmountMinor == usd(20))
        #expect(entry.foreignCurrencyCode == "USD")
        #expect(entry.amountMinor == rs(1_680))
    }
}

@MainActor
@Suite struct ForexStoreTests {
    let dec1 = DayKey(20_261_201)

    private func makeTrip(_ store: FiniStore) -> Trip {
        let trip = store.addTrip(name: "New York", start: dec1)
        store.updateTrip(trip) { $0.currencyCode = "USD" }
        return trip
    }

    /// An expense paid from the trip's forex, valued the way the app does it.
    @discardableResult
    private func spend(_ cents: Int, on trip: Trip, store: FiniStore, shares: [ShareDraft] = []) -> LedgerEntry {
        let status = store.forexStatus(for: trip)
        let value = Forex.bookValue(of: cents, balanceForeign: status.balanceForeign, bookValue: status.bookValue)
        return store.addEntry(EntryDraft(
            amountMinor: value, day: dec1, title: "Trip spend", trip: trip, shares: shares,
            foreignAmountMinor: cents, foreignCurrencyCode: "USD", fromForex: true
        ))
    }

    @Test func buyingSpendingAndConvertingBack() throws {
        let bed = try TestBed()
        let store = bed.store
        let profile = store.ensureProfile(today: dec1)
        store.updateProfile(profile) { $0.openingBalanceMinor = rs(50_000) }
        let trip = makeTrip(store)

        let purchase = store.buyForex(for: trip, paidMinor: rs(42_000), receivedForeignMinor: usd(500), day: dec1)
        #expect(purchase.kind == .forex)
        #expect(purchase.direction == .outflow)
        #expect(purchase.foreignCurrencyCode == "USD")
        var summary = store.budgetSummary(today: dec1)
        #expect(summary.bankBalance == rs(8_000))
        #expect(summary.left == rs(8_000))
        #expect(summary.forexHeld == rs(42_000))

        let lunch = spend(usd(30), on: trip, store: store)
        #expect(lunch.amountMinor == rs(2_520))
        #expect(lunch.fromForex)
        summary = store.budgetSummary(today: dec1)
        #expect(summary.left == rs(8_000))
        #expect(summary.spentThisCycle == rs(2_520))
        var status = store.forexStatus(for: trip)
        #expect(status.balanceForeign == usd(470))
        #expect(status.bookValue == rs(39_480))

        // More than is left can't be converted.
        #expect(store.convertForexBack(for: trip, foreignMinor: usd(471), receivedMinor: rs(1), day: dec1) == nil)

        let back = try #require(store.convertForexBack(for: trip, foreignMinor: usd(470), receivedMinor: rs(38_900), day: dec1))
        #expect(back.forexBookMinor == rs(39_480))
        status = store.forexStatus(for: trip)
        #expect(status.balanceForeign == 0)
        #expect(status.bookValue == 0)
        summary = store.budgetSummary(today: dec1)
        #expect(summary.bankBalance == rs(46_900))
        #expect(summary.left == rs(46_900))
        #expect(summary.forexHeld == 0)
        #expect(Calc.tripSummary(trip, entries: store.liveEntries()).total == rs(2_520))
    }

    @Test func aForexExpenseHasOnlyOneSource() throws {
        let bed = try TestBed()
        let store = bed.store
        let trip = makeTrip(store)
        let anu = store.addPersona(name: "Anu")
        let card = store.addCard(name: "HDFC", billingDay: 10, dueDay: 28, today: dec1)
        store.buyForex(for: trip, paidMinor: rs(42_000), receivedForeignMinor: usd(500), day: dec1)

        let entry = store.addEntry(EntryDraft(
            amountMinor: rs(2_520), day: dec1, card: card, trip: trip, paidBy: anu,
            foreignAmountMinor: usd(30), foreignCurrencyCode: "USD", fromForex: true
        ))
        #expect(entry.fromForex)
        #expect(entry.card == nil)
        #expect(entry.paidBy == nil)
        #expect(Calc.cardStatus(card, entries: store.liveEntries(), today: dec1).owed == 0)

        // Forex belongs to a trip; without one the flag is dropped.
        let stray = store.addEntry(EntryDraft(amountMinor: rs(100), day: dec1, fromForex: true))
        #expect(!stray.fromForex)
    }

    @Test func editingAForexExpenseKeepsItOnForex() throws {
        let bed = try TestBed()
        let store = bed.store
        let trip = makeTrip(store)
        store.buyForex(for: trip, paidMinor: rs(42_000), receivedForeignMinor: usd(500), day: dec1)
        let entry = spend(usd(30), on: trip, store: store)

        var draft = store.draft(from: entry)
        draft.title = "Bagels"
        store.updateEntry(entry, with: draft)
        #expect(entry.fromForex)
        #expect(entry.foreignAmountMinor == usd(30))
        #expect(store.forexStatus(for: trip).balanceForeign == usd(470))

        // What the entry itself may draw on, when it is being edited.
        #expect(store.forexStatus(for: trip, excluding: entry).balanceForeign == usd(500))
    }

    @Test func aTripHoldingForexCannotBeDeleted() throws {
        let bed = try TestBed()
        let store = bed.store
        let trip = makeTrip(store)
        store.buyForex(for: trip, paidMinor: rs(42_000), receivedForeignMinor: usd(500), day: dec1)

        #expect(!store.deleteTrip(trip))
        #expect(store.liveTrips().count == 1)

        store.convertForexBack(for: trip, foreignMinor: usd(500), receivedMinor: rs(41_000), day: dec1)
        #expect(store.deleteTrip(trip))
        #expect(store.liveTrips().isEmpty)
    }

    @Test func aSplitForexExpenseIsOwedBackInRupees() throws {
        let bed = try TestBed()
        let store = bed.store
        let trip = makeTrip(store)
        let anu = store.addPersona(name: "Anu")
        let bo = store.addPersona(name: "Bo")
        store.buyForex(for: trip, paidMinor: rs(42_000), receivedForeignMinor: usd(500), day: dec1)
        let before = store.budgetSummary(today: dec1).left

        spend(usd(30), on: trip, store: store, shares: [
            ShareDraft(persona: nil, amountMinor: rs(840)),
            ShareDraft(persona: anu, amountMinor: rs(840)),
            ShareDraft(persona: bo, amountMinor: rs(840)),
        ])
        let after = store.budgetSummary(today: dec1)
        #expect(after.owedToMe == rs(1_680))
        #expect(after.left == before + rs(1_680))
        #expect(after.spentThisCycle == rs(840))
    }

    /// The simulator script for this feature, through the real store and poster.
    @Test func salaryAndForeignTripWalkthrough() throws {
        let bed = try TestBed()
        let store = bed.store
        let nov28 = DayKey(20_261_128)
        let profile = store.ensureProfile(today: nov28)
        store.updateProfile(profile) { $0.openingBalanceMinor = rs(50_000) }
        store.addRule(
            title: "Salary", kind: .income, amountMinor: rs(80_000), frequency: .monthly,
            start: dec1, isVariable: true
        )
        let poster = RecurringPoster(store: store)
        poster.run(today: nov28)

        func check(bank: Int, left: Int, _ comment: Comment) {
            let s = store.budgetSummary(today: dec1)
            #expect(s.bankBalance == rs(bank), comment)
            #expect(s.left == rs(left), comment)
        }

        #expect(poster.run(today: dec1) == 1)
        check(bank: 130_000, left: 130_000, "salary estimate")
        let salary = try #require(store.entriesToConfirm(through: dec1).first)
        store.confirm(salary, amountMinor: rs(82_350))
        check(bank: 132_350, left: 132_350, "salary confirmed")

        let trip = makeTrip(store)
        store.buyForex(for: trip, paidMinor: rs(42_000), receivedForeignMinor: usd(500), day: dec1)
        check(bank: 90_350, left: 90_350, "bought forex")

        spend(usd(30), on: trip, store: store)
        check(bank: 90_350, left: 90_350, "paid 30 dollars from forex")

        let card = store.addEntry(EntryDraft(
            amountMinor: rs(1_680), day: dec1, title: "Museum", trip: trip,
            foreignAmountMinor: usd(20), foreignCurrencyCode: "USD", isEstimate: true
        ))
        check(bank: 88_670, left: 88_670, "bank spend, estimated")
        store.confirm(card, amountMinor: rs(1_752))
        check(bank: 88_598, left: 88_598, "bank spend, confirmed")

        store.convertForexBack(for: trip, foreignMinor: usd(470), receivedMinor: rs(38_900), day: dec1)
        check(bank: 127_498, left: 127_498, "converted the rest back")
        #expect(store.forexStatus(for: trip).balanceForeign == 0)
        #expect(Calc.tripSummary(trip, entries: store.liveEntries()).total == rs(2_520 + 1_752))
    }
}

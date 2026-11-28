import FiniCore
import Foundation
import SwiftData
import Testing
@testable import Fini

/// A fresh in-memory database for one test.
@MainActor
struct TestBed {
    let container: ModelContainer
    let store: FiniStore

    init() throws {
        container = try Persistence.makeContainer(inMemory: true)
        store = FiniStore(context: container.mainContext)
    }

    /// Every entry row, including soft-deleted ones.
    func allEntryRows() throws -> [LedgerEntry] {
        try store.context.fetch(FetchDescriptor<LedgerEntry>())
    }
}

private func rs(_ rupees: Int) -> Int { rupees * 100 }

@MainActor
@Suite struct RecurringPosterTests {
    let nov28 = DayKey(20_261_128)

    @Test func runningTwiceCreatesNoDuplicates() throws {
        let bed = try TestBed()
        bed.store.addRule(title: "Salary", kind: .income, amountMinor: rs(80_000), frequency: .monthly, start: DayKey(20_261_201))
        let poster = RecurringPoster(store: bed.store)

        #expect(poster.run(today: nov28) == 0)
        #expect(poster.run(today: DayKey(20_261_201)) == 1)
        #expect(poster.run(today: DayKey(20_261_201)) == 0)
        #expect(poster.run(today: DayKey(20_261_202)) == 0)
        #expect(bed.store.liveEntries().count == 1)

        let entry = try #require(bed.store.liveEntries().first)
        #expect(entry.kind == .income)
        #expect(entry.amountMinor == rs(80_000))
        #expect(entry.dayKey == 20_261_201)
        #expect(entry.title == "Salary")
        #expect(entry.recurringRule != nil)
    }

    @Test func aTenDayGapPostsEveryDayOnce() throws {
        let bed = try TestBed()
        bed.store.addRule(title: "Coffee", kind: .expense, amountMinor: rs(120), frequency: .daily, start: DayKey(20_261_119))
        let poster = RecurringPoster(store: bed.store)

        #expect(poster.run(today: nov28) == 10)
        #expect(poster.run(today: nov28) == 0)
        let days = bed.store.liveEntries().map(\.dayKey).sorted()
        #expect(days == Array(20_261_119...20_261_128))
    }

    @Test func aDeletedOccurrenceStaysDeleted() throws {
        let bed = try TestBed()
        let rule = bed.store.addRule(title: "Gym", kind: .expense, amountMinor: rs(1_500), frequency: .monthly, start: DayKey(20_261_101))
        let poster = RecurringPoster(store: bed.store)
        #expect(poster.run(today: nov28) == 1)

        let posted = try #require(bed.store.liveEntries().first)
        bed.store.deleteEntry(posted)
        #expect(bed.store.liveEntries().isEmpty)

        // Even if the poster is made to look at the whole range again.
        rule.postedThroughDayKey = nil
        #expect(poster.run(today: nov28) == 0)
        #expect(bed.store.liveEntries().isEmpty)
        #expect(try bed.allEntryRows().count == 1)
    }

    @Test func editingARuleLeavesHistoryAlone() throws {
        let bed = try TestBed()
        let rule = bed.store.addRule(title: "Rent", kind: .expense, amountMinor: rs(20_000), frequency: .monthly, start: DayKey(20_261_105))
        let poster = RecurringPoster(store: bed.store)
        #expect(poster.run(today: nov28) == 1)

        bed.store.updateRule(rule) {
            $0.amountMinor = rs(22_000)
            $0.title = "Rent (new flat)"
        }
        #expect(poster.run(today: DayKey(20_261_205)) == 1)

        let entries = bed.store.liveEntries().sorted { $0.dayKey < $1.dayKey }
        #expect(entries.map(\.amountMinor) == [rs(20_000), rs(22_000)])
        #expect(entries.map(\.title) == ["Rent", "Rent (new flat)"])
    }

    @Test func pausedRulesSkipWhatTheyMissed() throws {
        let bed = try TestBed()
        let rule = bed.store.addRule(title: "Netflix", kind: .expense, amountMinor: rs(649), frequency: .monthly, start: DayKey(20_261_112))
        let poster = RecurringPoster(store: bed.store)
        bed.store.setPaused(rule, true)
        #expect(poster.run(today: nov28) == 0)

        bed.store.setPaused(rule, false)
        #expect(poster.run(today: DayKey(20_261_211)) == 0)
        #expect(poster.run(today: DayKey(20_261_212)) == 1)
        #expect(bed.store.liveEntries().map(\.dayKey) == [20_261_212])
    }

    @Test func deletingACardMovesItsBillsToTheBank() throws {
        let bed = try TestBed()
        let store = bed.store
        let profile = store.ensureProfile(today: nov28)
        store.updateProfile(profile) { $0.openingBalanceMinor = rs(10_000) }
        let card = store.addCard(name: "HDFC", billingDay: 10, dueDay: 28, today: nov28)
        let rule = store.addRule(
            title: "Spotify", kind: .expense, amountMinor: rs(119), frequency: .monthly,
            start: DayKey(20_261_129), card: card
        )
        let poster = RecurringPoster(store: store)
        poster.run(today: nov28)

        // Before: the bill is ahead, so it already counts against what's left.
        #expect(store.budgetSummary(today: nov28).left == rs(10_000) - rs(119))

        store.deleteCard(card)
        #expect(rule.card == nil)
        #expect(store.budgetSummary(today: nov28).left == rs(10_000) - rs(119))

        // When it posts it comes out of the bank, and the headline doesn't jump.
        let nov29 = DayKey(20_261_129)
        #expect(poster.run(today: nov29) == 1)
        let after = store.budgetSummary(today: nov29)
        #expect(after.bankBalance == rs(10_000) - rs(119))
        #expect(after.left == rs(10_000) - rs(119))
    }

    @Test func ruleChargedToACardPostsToThatCard() throws {
        let bed = try TestBed()
        let card = bed.store.addCard(name: "HDFC", billingDay: 10, dueDay: 28, today: nov28)
        bed.store.addRule(
            title: "Spotify", kind: .expense, amountMinor: rs(119), frequency: .monthly,
            start: nov28, card: card
        )
        #expect(RecurringPoster(store: bed.store).run(today: nov28) == 1)
        let status = Calc.cardStatus(card, entries: bed.store.liveEntries(), today: nov28)
        #expect(status.owed == rs(119))
        #expect(bed.store.budgetSummary(today: nov28).bankBalance == 0)
    }
}

@MainActor
@Suite struct StoreTests {
    let nov28 = DayKey(20_261_128)

    @Test func writesStampUpdatedAt() throws {
        let bed = try TestBed()
        let entry = bed.store.addEntry(EntryDraft(amountMinor: rs(450), day: nov28, title: "  Lunch "))
        #expect(entry.title == "Lunch")
        let before = entry.updatedAt
        Thread.sleep(forTimeInterval: 0.01)

        var draft = bed.store.draft(from: entry)
        draft.amountMinor = rs(500)
        bed.store.updateEntry(entry, with: draft)
        #expect(entry.amountMinor == rs(500))
        #expect(entry.updatedAt > before)
    }

    @Test func deletesAreSoft() throws {
        let bed = try TestBed()
        let anu = bed.store.addPersona(name: "Anu")
        let entry = bed.store.addEntry(EntryDraft(
            amountMinor: rs(600), day: nov28, title: "Dinner",
            shares: [ShareDraft(persona: nil, amountMinor: rs(300)), ShareDraft(persona: anu, amountMinor: rs(300))]
        ))
        #expect(bed.store.liveEntries().count == 1)

        bed.store.deleteEntry(entry)
        #expect(bed.store.liveEntries().isEmpty)
        let rows = try bed.allEntryRows()
        #expect(rows.count == 1)
        #expect(rows[0].deletedAt != nil)
        #expect(rows[0].shares.allSatisfy { $0.deletedAt != nil })

        bed.store.deletePersona(anu)
        #expect(bed.store.livePersonas().isEmpty)
        #expect(try bed.store.context.fetch(FetchDescriptor<Persona>()).count == 1)
    }

    @Test func categoriesSeedOnce() throws {
        let bed = try TestBed()
        bed.store.seedCategoriesIfNeeded()
        let count = bed.store.liveCategories().count
        #expect(count == DefaultCategories.all.count)
        bed.store.seedCategoriesIfNeeded()
        #expect(bed.store.liveCategories().count == count)
        #expect(!bed.store.liveCategories(kind: .income).isEmpty)
        #expect(bed.store.liveCategories(kind: .expense).allSatisfy { $0.kind == .expense })
    }

    @Test func profileIsCreatedOnce() throws {
        let bed = try TestBed()
        let first = bed.store.ensureProfile(today: nov28)
        let second = bed.store.ensureProfile(today: nov28)
        #expect(first.id == second.id)
        #expect(first.openingDayKey == nov28.value)
        #expect(!first.currencyCode.isEmpty)
    }

    @Test func splitSharesRoundTripThroughTheStore() throws {
        let bed = try TestBed()
        let anu = bed.store.addPersona(name: "Anu")
        let bo = bed.store.addPersona(name: "Bo")
        let entry = bed.store.addEntry(EntryDraft(
            amountMinor: rs(900), day: nov28,
            shares: [
                ShareDraft(persona: nil, amountMinor: rs(300)),
                ShareDraft(persona: anu, amountMinor: rs(300)),
                ShareDraft(persona: bo, amountMinor: rs(300)),
            ]
        ))
        let snapshot = entry.snapshot
        #expect(snapshot.myShare == rs(300))
        #expect(snapshot.personaDelta(for: anu.id) == rs(300))
        #expect(snapshot.personaDelta(for: bo.id) == rs(300))

        // Editing replaces the shares rather than adding to them.
        var draft = bed.store.draft(from: entry)
        #expect(draft.shares.count == 3)
        draft.shares = [ShareDraft(persona: nil, amountMinor: rs(400)), ShareDraft(persona: anu, amountMinor: rs(500))]
        bed.store.updateEntry(entry, with: draft)
        #expect(entry.liveShares.count == 2)
        #expect(entry.snapshot.myShare == rs(400))
        #expect(entry.snapshot.personaDelta(for: bo.id) == 0)
    }

    @Test func aSplitWithOnlyMeIsAPlainExpense() throws {
        let bed = try TestBed()
        let entry = bed.store.addEntry(EntryDraft(
            amountMinor: rs(450), day: nov28, shares: [ShareDraft(persona: nil, amountMinor: rs(450))]
        ))
        #expect(!entry.isSplit)
        #expect(entry.snapshot.myShare == rs(450))
    }

    @Test func aPersonasPaymentNeverUsesMyCard() throws {
        let bed = try TestBed()
        let anu = bed.store.addPersona(name: "Anu")
        let card = bed.store.addCard(name: "HDFC", billingDay: 10, dueDay: 28, today: nov28)
        let entry = bed.store.addEntry(EntryDraft(amountMinor: rs(500), day: nov28, card: card, paidBy: anu))
        #expect(entry.card == nil)
        #expect(Calc.cardStatus(card, entries: bed.store.liveEntries(), today: nov28).owed == 0)
    }

    @Test func balanceCorrectionWritesAnAdjustment() throws {
        let bed = try TestBed()
        let profile = bed.store.ensureProfile(today: nov28)
        bed.store.updateProfile(profile) { $0.openingBalanceMinor = rs(50_000) }
        bed.store.addEntry(EntryDraft(amountMinor: rs(450), day: nov28))

        bed.store.correctBalance(to: rs(49_000), today: nov28)
        #expect(bed.store.budgetSummary(today: nov28).bankBalance == rs(49_000))
        let adjustment = try #require(bed.store.liveEntries().first { $0.kind == .adjustment })
        #expect(adjustment.amountMinor == rs(550))
        #expect(adjustment.direction == .outflow)

        bed.store.correctBalance(to: rs(49_800), today: nov28)
        #expect(bed.store.budgetSummary(today: nov28).bankBalance == rs(49_800))

        let count = bed.store.liveEntries().count
        bed.store.correctBalance(to: rs(49_800), today: nov28)
        #expect(bed.store.liveEntries().count == count)
    }

    @Test func activeTripIsTheLatestOneCoveringTheDay() throws {
        let bed = try TestBed()
        let goa = bed.store.addTrip(name: "Goa", start: DayKey(20_261_120), end: DayKey(20_261_125))
        let delhi = bed.store.addTrip(name: "Delhi", start: DayKey(20_261_127))
        #expect(bed.store.activeTrip(on: DayKey(20_261_122))?.id == goa.id)
        #expect(bed.store.activeTrip(on: DayKey(20_261_126)) == nil)
        #expect(bed.store.activeTrip(on: nov28)?.id == delhi.id)

        bed.store.endTrip(delhi, on: nov28)
        #expect(bed.store.activeTrip(on: nov28)?.id == delhi.id)
        #expect(bed.store.activeTrip(on: DayKey(20_261_129)) == nil)
    }

    @Test func eraseRemovesEverythingEvenWithSplitsAndTrips() throws {
        let bed = try TestBed()
        let store = bed.store
        store.seedCategoriesIfNeeded()
        store.ensureProfile(today: nov28)
        let anu = store.addPersona(name: "Anu")
        let bo = store.addPersona(name: "Bo")
        let card = store.addCard(name: "HDFC", billingDay: 10, dueDay: 28, today: nov28)
        let trip = store.addTrip(name: "Goa", start: nov28, members: [anu, bo])
        store.addRule(title: "Rent", kind: .expense, amountMinor: rs(20_000), frequency: .monthly, start: nov28, card: card)
        RecurringPoster(store: store).run(today: nov28)
        store.addEntry(EntryDraft(
            amountMinor: rs(900), day: nov28, title: "Dinner", category: store.liveCategories().first, trip: trip,
            shares: [
                ShareDraft(persona: nil, amountMinor: rs(300)),
                ShareDraft(persona: anu, amountMinor: rs(300)),
                ShareDraft(persona: bo, amountMinor: rs(300)),
            ]
        ))
        store.settle(with: anu, amountMinor: rs(300), direction: .inflow, day: nov28, trip: trip)
        store.payCard(card, amountMinor: rs(500), day: nov28)

        store.eraseEverything()

        let context = store.context
        #expect(try context.fetch(FetchDescriptor<LedgerEntry>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<SplitShare>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<RecurringRule>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<Trip>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<CreditCard>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<Persona>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<SpendCategory>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<Profile>()).isEmpty)

        // And the app can start again from scratch afterwards.
        store.seedCategoriesIfNeeded()
        #expect(store.liveCategories().count == DefaultCategories.all.count)
        #expect(!store.ensureProfile(today: nov28).onboardingDone)
    }

    /// The plan's walkthrough, this time through the real store and poster.
    @Test func walkthroughThroughTheStore() throws {
        let bed = try TestBed()
        let store = bed.store
        let profile = store.ensureProfile(today: nov28)
        store.updateProfile(profile) { $0.openingBalanceMinor = rs(50_000) }
        store.addRule(title: "Salary", kind: .income, amountMinor: rs(80_000), frequency: .monthly, start: DayKey(20_261_201))
        store.addRule(title: "Rent", kind: .expense, amountMinor: rs(20_000), frequency: .monthly, start: DayKey(20_261_205))
        let poster = RecurringPoster(store: store)
        poster.run(today: nov28)

        func check(_ today: DayKey, bank: Int, headline: Int, _ comment: Comment) {
            let s = store.budgetSummary(today: today)
            #expect(s.bankBalance == rs(bank), comment)
            #expect(s.left == rs(headline), comment)
        }

        check(nov28, bank: 50_000, headline: 50_000, "1 onboarding")

        store.addEntry(EntryDraft(amountMinor: rs(450), day: nov28, title: "Lunch"))
        check(nov28, bank: 49_550, headline: 49_550, "2 lunch")

        let card = store.addCard(name: "HDFC", billingDay: 10, dueDay: 28, today: nov28)
        store.addEntry(EntryDraft(amountMinor: rs(1_200), day: nov28, title: "Shoes", card: card))
        check(nov28, bank: 49_550, headline: 48_350, "3a card charge")

        store.payCard(card, amountMinor: rs(1_200), day: nov28)
        check(nov28, bank: 48_350, headline: 48_350, "3b pay bill")

        let anu = store.addPersona(name: "Anu")
        let bo = store.addPersona(name: "Bo")
        func equalShares(_ total: Int, payer: Persona?) -> [ShareDraft] {
            let people: [Persona?] = [nil, anu, bo]
            let shares = SplitCalculator.equal(total: total, participants: people.map { $0?.id }, payer: payer?.id)
            return zip(people, shares).map { ShareDraft(persona: $0, amountMinor: $1.amount) }
        }
        store.addEntry(EntryDraft(amountMinor: rs(900), day: nov28, title: "Dinner", shares: equalShares(rs(900), payer: nil)))
        check(nov28, bank: 47_450, headline: 48_050, "4a split 900")

        store.settle(with: anu, amountMinor: rs(300), direction: .inflow, day: nov28)
        check(nov28, bank: 47_750, headline: 48_050, "4b Anu settles")

        let trip = store.addTrip(name: "Goa", start: nov28, members: [anu, bo])
        #expect(store.activeTrip(on: nov28)?.id == trip.id)
        store.addEntry(EntryDraft(amountMinor: rs(600), day: nov28, title: "Cab", trip: trip, shares: equalShares(rs(600), payer: nil)))
        check(nov28, bank: 47_150, headline: 47_850, "5a trip, I pay 600")

        store.addEntry(EntryDraft(
            amountMinor: rs(1_500), day: nov28, title: "Hotel", trip: trip, paidBy: anu,
            shares: equalShares(rs(1_500), payer: anu)
        ))
        check(nov28, bank: 47_150, headline: 47_350, "5b trip, Anu pays 1,500")

        let balances = Calc.personaBalances(entries: store.liveEntries(), today: nov28)
        #expect(balances[anu.id] == -rs(300))
        #expect(balances[bo.id] == rs(500))
        let summary = Calc.tripSummary(trip, entries: store.liveEntries())
        #expect(summary.total == rs(2_100))
        #expect(summary.myShare == rs(700))
        #expect(summary.balances[anu.id] == -rs(300))
        #expect(summary.balances[bo.id] == rs(200))

        store.endTrip(trip, on: nov28)

        let dec5 = DayKey(20_261_205)
        #expect(poster.run(today: dec5) == 2)
        #expect(poster.run(today: dec5) == 0)
        check(dec5, bank: 107_150, headline: 107_350, "6 salary and rent posted")
    }
}

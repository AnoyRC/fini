import FiniCore
import Foundation
import SwiftData
import Testing
@testable import Fini

private func rs(_ rupees: Int) -> Int { rupees * 100 }

/// A new device: categories seeded and an empty profile, as at first launch.
@MainActor
func freshDevice() throws -> TestBed {
    let bed = try TestBed()
    bed.store.seedCategoriesIfNeeded()
    bed.store.ensureProfile(today: DayKey(20_261_128))
    return bed
}

/// Notes every row as taken by the server.
@MainActor
func markAllSynced(_ store: FiniStore) {
    store.markSynced(store.allChanges())
}

/// Everything sync has to carry, through the real store and poster: the
/// store walkthrough, plus a bill on a card, a salary that varies, a trip in
/// another currency with forex, and a confirmed estimate.
@MainActor
struct Filled {
    let card: CreditCard
    let anu: Persona
    let bo: Persona
    let trip: Trip
    let abroad: Trip

    init(_ store: FiniStore) {
        let nov28 = DayKey(20_261_128)
        let profile = store.ensureProfile(today: nov28)
        store.updateProfile(profile) {
            $0.displayName = "Sam"
            $0.currencyCode = "INR"
            $0.openingBalanceMinor = rs(50_000)
            $0.onboardingDone = true
        }
        let salary = store.liveCategories().first { $0.name == "Salary" }
        store.addRule(
            title: "Salary", kind: .income, amountMinor: rs(80_000), frequency: .monthly,
            start: DayKey(20_261_201), category: salary, isVariable: true
        )
        card = store.addCard(name: "HDFC", billingDay: 10, dueDay: 28, owedMinor: rs(2_000), billedMinor: rs(1_000), today: nov28)
        store.addRule(title: "Netflix", kind: .expense, amountMinor: rs(649), frequency: .monthly, start: DayKey(20_261_203), card: card)
        store.addRule(title: "Rent", kind: .expense, amountMinor: rs(20_000), frequency: .monthly, start: DayKey(20_261_205))
        let poster = RecurringPoster(store: store)
        poster.run(today: nov28)

        store.addEntry(EntryDraft(amountMinor: rs(450), day: nov28, title: "Lunch", category: store.liveCategories().first))
        store.addEntry(EntryDraft(amountMinor: rs(1_200), day: nov28, title: "Shoes", card: card))
        store.payCard(card, amountMinor: rs(1_200), day: nov28)

        anu = store.addPersona(name: "Anu", emoji: "🌸")
        bo = store.addPersona(name: "Bo")
        let (anu, bo) = (anu, bo)
        func equalShares(_ total: Int, payer: Persona?) -> [ShareDraft] {
            let people: [Persona?] = [nil, anu, bo]
            let shares = SplitCalculator.equal(total: total, participants: people.map { $0?.id }, payer: payer?.id)
            return zip(people, shares).map { ShareDraft(persona: $0, amountMinor: $1.amount) }
        }
        store.addEntry(EntryDraft(amountMinor: rs(900), day: nov28, title: "Dinner", card: card, shares: equalShares(rs(900), payer: nil)))
        store.settle(with: anu, amountMinor: rs(300), direction: .inflow, day: nov28)

        trip = store.addTrip(name: "Goa", emoji: "🏖️", start: nov28, budgetMinor: rs(10_000), members: [anu, bo])
        store.addEntry(EntryDraft(amountMinor: rs(600), day: nov28, title: "Cab", trip: trip, shares: equalShares(rs(600), payer: nil)))
        store.addEntry(EntryDraft(
            amountMinor: rs(1_500), day: nov28, title: "Hotel", trip: trip, paidBy: anu,
            shares: equalShares(rs(1_500), payer: anu)
        ))
        store.endTrip(trip, on: nov28)

        abroad = store.addTrip(name: "Tokyo", start: nov28, members: [anu], currencyCode: "JPY")
        store.buyForex(for: abroad, paidMinor: rs(56_000), receivedForeignMinor: 100_000, day: nov28)
        store.addEntry(EntryDraft(
            amountMinor: rs(5_600), day: nov28, title: "Ramen", trip: abroad,
            foreignAmountMinor: 10_000, foreignCurrencyCode: "JPY", fromForex: true
        ))
        store.convertForexBack(for: abroad, foreignMinor: 20_000, receivedMinor: rs(10_500), day: nov28)

        let dec5 = DayKey(20_261_205)
        poster.run(today: dec5)
        if let estimate = store.entriesToConfirm(through: dec5).first {
            store.confirm(estimate, amountMinor: rs(83_250))
        }
    }
}

/// The acceptance test for sync: the same headline, the same balance for
/// every person, the same status for every card, deleted ones included.
@MainActor
func expectSameMoney(_ a: FiniStore, _ b: FiniStore, _ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation) {
    for day in [DayKey(20_261_128), DayKey(20_261_205), DayKey(20_261_231)] {
        #expect(a.budgetSummary(today: day) == b.budgetSummary(today: day), comment, sourceLocation: sourceLocation)
        #expect(
            Calc.personaBalances(entries: a.liveEntries(), today: day) == Calc.personaBalances(entries: b.liveEntries(), today: day),
            comment, sourceLocation: sourceLocation
        )
        let aCards = a.syncRows().cards
        let bCards = b.syncRows().cards
        #expect(Set(aCards.keys) == Set(bCards.keys), comment, sourceLocation: sourceLocation)
        for (id, card) in aCards {
            guard let other = bCards[id] else { continue }
            #expect(
                Calc.cardStatus(card, entries: a.liveEntries(), today: day) == Calc.cardStatus(other, entries: b.liveEntries(), today: day),
                comment, sourceLocation: sourceLocation
            )
        }
    }
    for trip in a.liveTrips() {
        let other = b.liveTrips().first { $0.id == trip.id }
        #expect(other != nil, comment, sourceLocation: sourceLocation)
        if let other {
            #expect(Calc.tripSummary(trip, entries: a.liveEntries()) == Calc.tripSummary(other, entries: b.liveEntries()), comment, sourceLocation: sourceLocation)
            #expect(a.forexStatus(for: trip) == b.forexStatus(for: other), comment, sourceLocation: sourceLocation)
        }
    }
}

@MainActor
func shareRowCount(_ store: FiniStore) -> Int {
    store.fetch(FetchDescriptor<SplitShare>()).count
}

// MARK: - Stamps and the "needs sending" mark

@MainActor
@Suite struct SyncStampingTests {
    let nov28 = DayKey(20_261_128)

    @Test func rowsTheAppMakesByItselfGetDerivedIDsAndStampZero() throws {
        let bed = try freshDevice()
        let profile = try #require(bed.store.existingProfile())
        #expect(profile.id == DerivedID.profile)
        #expect(SyncStamp.millis(profile.updatedAt) == 0)
        #expect(profile.createdAt > SyncStamp.floor, "lists sort by createdAt, so it stays real")
        for category in bed.store.liveCategories() {
            #expect(category.id == DerivedID.category(kind: category.kind, name: category.name))
            #expect(SyncStamp.millis(category.updatedAt) == 0)
        }
    }

    @Test func editingARowAtStampZeroGivesItARealStamp() throws {
        let bed = try freshDevice()
        let profile = try #require(bed.store.existingProfile())
        markAllSynced(bed.store)
        bed.store.updateProfile(profile) { $0.displayName = "Sam" }
        #expect(SyncStamp.millis(profile.updatedAt) > 0)
        #expect(!profile.isSynced)
    }

    @Test func aStampFromAFastClockStillMovesForward() throws {
        let bed = try freshDevice()
        let persona = bed.store.addPersona(name: "Anu")
        let ahead = Date.now.addingTimeInterval(600)
        persona.updatedAt = SyncStamp.rounded(ahead)
        bed.store.updatePersona(persona) { $0.name = "Anu M" }
        #expect(SyncStamp.millis(persona.updatedAt) == SyncStamp.millis(ahead) + 1)
    }

    @Test func newRowsNeedSending() throws {
        let bed = try freshDevice()
        let persona = bed.store.addPersona(name: "Anu")
        let entry = bed.store.addEntry(EntryDraft(amountMinor: rs(10), day: nov28))
        #expect(!persona.isSynced)
        #expect(!entry.isSynced)
        #expect(bed.store.unsentChanges().contains { $0.id == entry.id })
    }

    /// Every writing method leaves the rows it changed unsent, with a
    /// newer stamp than they had.
    @Test func everyWriteMarksWhatItChanged() throws {
        let bed = try freshDevice()
        let store = bed.store
        let filled = Filled(store)

        /// Marks everything sent, runs `write`, and checks the rows it names.
        func check(_ what: Comment, _ write: () -> [any SyncedModel]) {
            markAllSynced(store)
            let stampsBefore = Dictionary(uniqueKeysWithValues: store.syncRows().all.map { ($0.id, SyncStamp.millis($0.updatedAt)) })
            let changed = write()
            #expect(!changed.isEmpty, what)
            for row in changed {
                #expect(!row.isSynced, what)
                if let before = stampsBefore[row.id] {
                    #expect(SyncStamp.millis(row.updatedAt) > before, what)
                }
                #expect(store.unsentChanges().contains { $0.id == row.id }, what)
            }
        }

        let profile = try #require(store.existingProfile())
        check("update profile") { store.updateProfile(profile) { $0.cycleStartDay = 5 }; return [profile] }
        check("correct balance") {
            let before = Set(store.liveEntries().map(\.id))
            store.correctBalance(to: rs(1), today: nov28)
            return store.liveEntries().filter { !before.contains($0.id) }
        }
        var entry: LedgerEntry!
        check("add entry") { entry = store.addEntry(EntryDraft(amountMinor: rs(5), day: nov28)); return [entry] }
        check("update entry") {
            var draft = store.draft(from: entry)
            draft.amountMinor = rs(6)
            store.updateEntry(entry, with: draft)
            return [entry]
        }
        check("delete entry") { store.deleteEntry(entry); return [entry] }

        var rule: RecurringRule!
        check("add rule") {
            rule = store.addRule(title: "Gym", kind: .expense, amountMinor: rs(1_000), frequency: .monthly, start: nov28, card: filled.card)
            return [rule]
        }
        check("update rule") { store.updateRule(rule) { $0.amountMinor = rs(1_100) }; return [rule] }
        check("pause rule") { store.setPaused(rule, true); return [rule] }

        var card: CreditCard!
        check("add card") { card = store.addCard(name: "Amex", billingDay: 1, dueDay: 20, today: nov28); return [card] }
        check("update card") { store.updateCard(card) { $0.last4 = "1234" }; return [card] }
        check("pay card") { [store.payCard(card, amountMinor: rs(100), day: nov28)] }
        check("delete card, moving its bills to the bank") {
            let bills = store.liveRules().filter { $0.card?.id == filled.card.id }
            store.deleteCard(filled.card)
            return [filled.card] + bills
        }
        check("delete rule") { store.deleteRule(rule); return [rule] }

        var persona: Persona!
        check("add person") { persona = store.addPersona(name: "Cy"); return [persona] }
        check("update person") { store.updatePersona(persona) { $0.emoji = "🦊" }; return [persona] }
        check("settle") { [store.settle(with: persona, amountMinor: rs(50), direction: .outflow, day: nov28)] }
        check("delete person") { store.deletePersona(persona); return [persona] }

        var trip: Trip!
        check("add trip") { trip = store.addTrip(name: "Ooty", start: nov28, members: [filled.anu], currencyCode: "USD"); return [trip] }
        check("update trip") { store.updateTrip(trip) { $0.members = [filled.anu, filled.bo] }; return [trip] }
        check("end trip") { store.endTrip(trip, on: nov28); return [trip] }
        check("buy forex") { [store.buyForex(for: trip, paidMinor: rs(840), receivedForeignMinor: 1_000, day: nov28)] }
        check("convert forex back") { [store.convertForexBack(for: trip, foreignMinor: 1_000, receivedMinor: rs(830), day: nov28)!] }
        check("delete trip") { #expect(store.deleteTrip(trip)); return [trip] }

        let salary = try #require(store.liveRules().first { $0.title == "Salary" })
        let posted = store.addEntry(
            EntryDraft(kind: .income, amountMinor: rs(80_000), day: DayKey(20_261_231), isEstimate: true),
            rule: salary, occurrenceKey: "test|20261231"
        )
        check("confirm an estimate, and the rule follows") {
            store.confirm(posted, amountMinor: rs(81_000))
            return [posted, salary]
        }
    }

    @Test func aRowEditedWhileItsSendIsInTheAirStaysUnsent() throws {
        let bed = try freshDevice()
        let persona = bed.store.addPersona(name: "Anu")
        let sent = bed.store.unsentChanges()
        bed.store.updatePersona(persona) { $0.name = "Anu M" }
        bed.store.markSynced(sent)
        #expect(!persona.isSynced)
        #expect(bed.store.unsentChanges().contains { $0.id == persona.id })
        bed.store.markSynced(bed.store.unsentChanges())
        #expect(persona.isSynced)
    }
}

// MARK: - The poster

@MainActor
@Suite struct SyncPosterTests {
    @Test func twoDevicesPostTheSameOccurrenceAsTheSameRecord() throws {
        let a = try freshDevice()
        let b = try freshDevice()
        let rule = a.store.addRule(title: "Rent", kind: .expense, amountMinor: rs(20_000), frequency: .monthly, start: DayKey(20_261_205))
        b.store.applySynced(a.store.unsentChanges())
        markAllSynced(a.store)
        let bRule = try #require(b.store.liveRules().first { $0.id == rule.id })
        #expect(rule.isSynced && bRule.isSynced)

        let jan10 = DayKey(20_270_110)
        #expect(RecurringPoster(store: a.store).run(today: jan10) == 2)
        #expect(RecurringPoster(store: b.store).run(today: jan10) == 2)

        let aPosted = a.store.liveEntries().filter { $0.recurringRule?.id == rule.id }
        let bPosted = b.store.liveEntries().filter { $0.recurringRule?.id == rule.id }
        #expect(Set(aPosted.map(\.id)) == Set(bPosted.map(\.id)))
        #expect(aPosted.allSatisfy { SyncStamp.millis($0.updatedAt) == 0 })
        // Moving postedThroughDayKey forward is bookkeeping, not an edit.
        #expect(rule.isSynced)
        #expect(bRule.isSynced)
        #expect(rule.postedThroughDayKey == jan10.value)
    }
}

// MARK: - Documents and applying them

@MainActor
@Suite struct SyncApplyTests {
    @Test func aRoundTripGivesTheSameMoney() throws {
        let a = try freshDevice()
        let filled = Filled(a.store)
        let b = try freshDevice()

        b.store.applySynced(a.store.allChanges())
        expectSameMoney(a.store, b.store, "after the first copy")
        #expect(b.store.fetch(FetchDescriptor<SpendCategory>()).count == DefaultCategories.all.count, "no doubled categories")
        #expect(b.store.fetch(FetchDescriptor<Profile>()).count == 1, "one profile")
        #expect(b.store.existingProfile()?.onboardingDone == true)
        #expect(b.store.existingProfile()?.displayName == "Sam")
        #expect(b.store.unsentChanges().isEmpty, "what arrived from the server has nothing to send back")

        // Lists sort by createdAt, so it has to arrive exactly. (Rows made
        // in the same millisecond tie and may list in either order.)
        let aCreated = Dictionary(uniqueKeysWithValues: a.store.syncRows().all.map { ($0.id, SyncStamp.millis($0.createdAt)) })
        let bCreated = Dictionary(uniqueKeysWithValues: b.store.syncRows().all.map { ($0.id, SyncStamp.millis($0.createdAt)) })
        #expect(aCreated == bCreated)
        let bTrip = try #require(b.store.liveTrips().first { $0.id == filled.trip.id })
        #expect(Set(bTrip.liveMembers.map(\.id)) == Set(filled.trip.liveMembers.map(\.id)))

        // Delete a card and a person on A and carry only what changed.
        markAllSynced(a.store)
        a.store.deleteCard(filled.card)
        a.store.deletePersona(filled.bo)
        let changed = a.store.unsentChanges()
        #expect(Set(changed.map(\.collection)) == [.card, .persona, .rule], "the card, the person and the bill moved to the bank")
        b.store.applySynced(changed)
        expectSameMoney(a.store, b.store, "after deleting a card and a person")

        // The deleted card is still a row on B, and old entries still point at it.
        let bCard = try #require(b.store.syncRows().cards[filled.card.id])
        #expect(!bCard.isLive)
        #expect(b.store.liveEntries().contains { $0.card?.id == filled.card.id })

        // B's poster finds nothing new to post: every occurrence came across.
        #expect(RecurringPoster(store: b.store).run(today: DayKey(20_261_205)) == 0)
    }

    @Test func applyingTheSameRecordsTwiceChangesNothing() throws {
        let a = try freshDevice()
        _ = Filled(a.store)
        let b = try freshDevice()
        let changes = a.store.allChanges()
        b.store.applySynced(changes)
        let shares = shareRowCount(b.store)
        let before = b.store.allChanges()

        b.store.applySynced(changes)
        #expect(shareRowCount(b.store) == shares, "no share rows were retired and added again")
        #expect(b.store.allChanges() == before)
        #expect(b.store.unsentChanges().isEmpty)
    }

    @Test func theServerEchoingThisDevicesOwnSendChangesNothing() throws {
        let a = try freshDevice()
        _ = Filled(a.store)
        let sent = a.store.unsentChanges()
        a.store.markSynced(sent)
        let shares = shareRowCount(a.store)
        let before = a.store.allChanges()
        a.store.applySynced(sent)
        #expect(shareRowCount(a.store) == shares)
        #expect(a.store.allChanges() == before)
    }

    @Test func anEditArrivesInPlace() throws {
        let a = try freshDevice()
        let filled = Filled(a.store)
        let b = try freshDevice()
        b.store.applySynced(a.store.allChanges())
        markAllSynced(a.store)
        // A view on B holds this object; it must be the same object after.
        let held = try #require(b.store.livePersonas().first { $0.id == filled.anu.id })

        a.store.updatePersona(filled.anu) { $0.name = "Anu M" }
        let dinner = try #require(a.store.liveEntries().first { $0.title == "Dinner" })
        var draft = a.store.draft(from: dinner)
        draft.amountMinor = rs(1_200)
        draft.shares = [ShareDraft(persona: nil, amountMinor: rs(600)), ShareDraft(persona: filled.anu, amountMinor: rs(600))]
        a.store.updateEntry(dinner, with: draft)
        b.store.applySynced(a.store.unsentChanges())

        #expect(held.name == "Anu M")
        #expect(b.store.livePersonas().first { $0.id == filled.anu.id } === held)
        let bDinner = try #require(b.store.liveEntries().first { $0.id == dinner.id })
        #expect(bDinner.liveShares.map(\.amountMinor) == [rs(600), rs(600)])
        expectSameMoney(a.store, b.store, "after editing a split")
    }

    @Test func aRulesPostedThroughDayKeepsTheFurthest() throws {
        let a = try freshDevice()
        let rule = a.store.addRule(title: "Rent", kind: .expense, amountMinor: rs(100), frequency: .monthly, start: DayKey(20_261_205))
        let b = try freshDevice()
        b.store.applySynced(a.store.unsentChanges())
        RecurringPoster(store: b.store).run(today: DayKey(20_270_110))

        // A, behind, edits the rule; its copy says it has posted through nothing.
        a.store.updateRule(rule) { $0.amountMinor = rs(120) }
        b.store.applySynced(a.store.unsentChanges())
        let bRule = try #require(b.store.liveRules().first)
        #expect(bRule.amountMinor == rs(120))
        #expect(bRule.postedThroughDayKey == 20_270_110)
    }

    @Test func recordsTravelInTheShapeTheServerExpects() throws {
        let a = try freshDevice()
        _ = Filled(a.store)
        let changes = a.store.allChanges()
        let json = try JSONEncoder().encode(changes)
        let decoded = try JSONDecoder().decode([SyncChange].self, from: json)
        #expect(decoded == changes)

        let objects = try #require(try JSONSerialization.jsonObject(with: json) as? [[String: Any]])
        for object in objects {
            let id = try #require(object["id"] as? String)
            #expect(id == id.lowercased(), "UUIDs go out in lower case")
            #expect(object.keys.contains("deletedAt"), "deletedAt is always there, null when live")
            #expect(object["updatedAt"] is Int)
            #expect(object["data"] is [String: Any])
        }
        let entry = try #require(objects.first { $0["collection"] as? String == "entry" && ($0["data"] as? [String: Any])?["categoryId"] != nil })
        let categoryID = try #require((entry["data"] as? [String: Any])?["categoryId"] as? String)
        #expect(categoryID == categoryID.lowercased())
    }
}

// MARK: - Stores made before sync

@MainActor
@Suite struct SyncAdoptIDTests {
    /// A store as the app made it before sync: random IDs and real stamps.
    private func oldStore() throws -> (TestBed, LedgerEntry, RecurringRule) {
        let bed = try TestBed()
        let context = bed.store.context
        context.insert(Profile(currencyCode: "INR", openingDayKey: 20_261_101))
        for (index, seed) in DefaultCategories.all.enumerated() {
            context.insert(SpendCategory(name: seed.name, symbol: seed.symbol, colorHex: seed.colorHex, kind: seed.kind, sortOrder: index))
        }
        try context.save()
        let food = try #require(bed.store.liveCategories().first { $0.name == "Food" })
        let entry = bed.store.addEntry(EntryDraft(amountMinor: rs(10), day: DayKey(20_261_128), category: food))
        let rule = bed.store.addRule(title: "Lunch", kind: .expense, amountMinor: rs(10), frequency: .daily, start: DayKey(20_261_128), category: food)
        return (bed, entry, rule)
    }

    @Test func aStoreThatNeverSyncedTakesTheDerivedIDs() throws {
        let (bed, entry, rule) = try oldStore()
        let profileStamp = try #require(bed.store.existingProfile()).updatedAt
        #expect(bed.store.existingProfile()?.id != DerivedID.profile)

        bed.store.adoptDerivedIDsIfNeverSynced()
        let profile = try #require(bed.store.existingProfile())
        #expect(profile.id == DerivedID.profile)
        #expect(profile.updatedAt == profileStamp, "a real setup keeps its stamp")
        for category in bed.store.liveCategories() {
            #expect(category.id == DerivedID.category(kind: category.kind, name: category.name))
        }
        let food = DerivedID.category(kind: .expense, name: "Food")
        #expect(entry.category?.id == food)
        #expect(rule.category?.id == food)

        // Running it again changes nothing.
        bed.store.adoptDerivedIDsIfNeverSynced()
        #expect(bed.store.liveCategories().count == DefaultCategories.all.count)
    }

    @Test func aStoreThatHasSyncedIsLeftAlone() throws {
        let (bed, entry, _) = try oldStore()
        entry.isSynced = true
        try bed.store.context.save()
        let before = bed.store.existingProfile()?.id
        bed.store.adoptDerivedIDsIfNeverSynced()
        #expect(bed.store.existingProfile()?.id == before)
    }
}

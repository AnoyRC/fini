#if DEBUG
import FiniCore
import Foundation

/// Sample data for screenshots and manual testing, loaded with the
/// `-finiDemo YES` launch argument. It only fills a store that has no entries.
@MainActor
enum DemoData {
    static func seedIfEmpty(store: FiniStore, today: DayKey) {
        guard store.liveEntries().isEmpty, store.liveRules().isEmpty else { return }
        func rs(_ rupees: Int) -> Int { rupees * 100 }
        func category(_ name: String) -> SpendCategory? {
            store.liveCategories().first { $0.name == name }
        }

        let profile = store.ensureProfile(today: today)
        store.updateProfile(profile) {
            $0.displayName = "Sam"
            $0.currencyCode = "INR"
            $0.openingBalanceMinor = rs(50_000)
            $0.openingDayKey = today.adding(days: -6).value
            $0.onboardingDone = true
        }

        let nextMonth = today.startOfMonth.adding(months: 1)
        store.addRule(
            title: "Salary", kind: .income, amountMinor: rs(80_000), frequency: .monthly,
            start: nextMonth, category: category("Salary")
        )
        store.addRule(
            title: "Rent", kind: .expense, amountMinor: rs(20_000), frequency: .monthly,
            start: nextMonth.adding(days: 4), category: category("Home")
        )

        let card = store.addCard(
            name: "HDFC Regalia", last4: "4821", limitMinor: rs(200_000),
            billingDay: today.adding(days: -8).day, dueDay: today.adding(days: 5).day,
            owedMinor: rs(8_000), billedMinor: rs(8_000), today: today.adding(days: -6)
        )
        store.addRule(
            title: "Netflix", kind: .expense, amountMinor: rs(649), frequency: .monthly,
            start: today.adding(days: -3), category: category("Subscriptions"), card: card
        )

        let anu = store.addPersona(name: "Anu", emoji: "🦊")
        let bo = store.addPersona(name: "Bo")

        func equal(_ total: Int, payer: Persona?) -> [ShareDraft] {
            let people: [Persona?] = [nil, anu, bo]
            let shares = SplitCalculator.equal(total: total, participants: people.map { $0?.id }, payer: payer?.id)
            return zip(people, shares).map { ShareDraft(persona: $0, amountMinor: $1.amount) }
        }

        store.addEntry(EntryDraft(amountMinor: rs(1_250), day: today.adding(days: -5), title: "Big Basket", category: category("Groceries")))
        store.addEntry(EntryDraft(amountMinor: rs(320), day: today.adding(days: -4), title: "Auto to work", category: category("Transport")))
        store.addEntry(EntryDraft(amountMinor: rs(2_400), day: today.adding(days: -3), title: "Running shoes", category: category("Shopping"), card: card))
        store.addEntry(EntryDraft(amountMinor: rs(180), day: today.adding(days: -2), title: "Coffee", category: category("Food")))
        store.addEntry(EntryDraft(
            amountMinor: rs(900), day: today.adding(days: -2), title: "Dinner at Toit",
            category: category("Food"), shares: equal(rs(900), payer: nil)
        ))

        let trip = store.addTrip(
            name: "Goa", emoji: "🏖️", start: today.adding(days: -1), budgetMinor: rs(15_000), members: [anu, bo]
        )
        store.addEntry(EntryDraft(
            amountMinor: rs(600), day: today.adding(days: -1), title: "Cab to airport",
            category: category("Transport"), trip: trip, shares: equal(rs(600), payer: nil)
        ))
        store.addEntry(EntryDraft(
            amountMinor: rs(1_500), day: today, title: "Beach shack lunch",
            category: category("Food"), trip: trip, paidBy: anu, shares: equal(rs(1_500), payer: anu)
        ))
        store.addEntry(EntryDraft(amountMinor: rs(450), day: today, title: "Lunch", category: category("Food")))
    }
}
#endif

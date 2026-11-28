import FiniCore
import Foundation
import Testing
@testable import Fini

@Suite struct NotificationPlannerTests {
    let nov28 = DayKey(20_261_128)

    private func card(owed: Int, billed: Int, payments: [EntrySnapshot] = [], today: DayKey) -> CardReminderInput {
        let snapshot = CardSnapshot(
            billingDay: 20, dueDay: 3, openingOwed: owed, openingStatement: billed, openingDay: DayKey(20_261_128)
        )
        let entries = payments.map { payment -> EntrySnapshot in
            var copy = payment
            copy.cardID = snapshot.id
            return copy
        }
        return CardReminderInput(
            id: snapshot.id, name: "HDFC",
            status: CardCycle.status(card: snapshot, entries: entries, today: today)
        )
    }

    private func plan(_ cards: [CardReminderInput], today: DayKey, cardAlerts: Bool = true, daily: Bool = false) -> [PlannedNotification] {
        NotificationPlanner.plan(
            cards: cards, today: today, currencyCode: "INR",
            cardAlerts: cardAlerts, dailyReminder: daily, dailyReminderMinutes: 21 * 60 + 30
        )
    }

    @Test func aBilledCardGetsThreeReminders() {
        let plans = plan([card(owed: 800_000, billed: 800_000, today: nov28)], today: nov28)
        #expect(plans.count == 3)
        #expect(plans.contains { $0.id.hasSuffix(".cycle") && $0.day == DayKey(20_261_220) })
        #expect(plans.contains { $0.id.hasSuffix(".soon") && $0.day == DayKey(20_261_130) })
        #expect(plans.contains { $0.id.hasSuffix(".due") && $0.day == DayKey(20_261_203) })
        #expect(plans.allSatisfy { $0.hour == 9 && $0.minute == 0 })
        #expect(plans.allSatisfy { $0.id.hasPrefix(NotificationPlanner.prefix) })
    }

    @Test func aCardWithNothingBilledOnlyAnnouncesTheNextCycle() {
        let plans = plan([card(owed: 120_000, billed: 0, today: nov28)], today: nov28)
        #expect(plans.count == 1)
        #expect(plans[0].id.hasSuffix(".cycle"))
    }

    @Test func payingTheBillCancelsTheDueReminders() {
        let payment = EntrySnapshot(kind: .cardPayment, amount: 800_000, day: nov28)
        let plans = plan([card(owed: 800_000, billed: 800_000, payments: [payment], today: nov28)], today: nov28)
        #expect(plans.count == 1)
        #expect(plans[0].id.hasSuffix(".cycle"))
    }

    @Test func remindersInThePastAreNotScheduled() {
        // 1 Dec: the "3 days before" moment (30 Nov) has gone; due day is still ahead.
        let dec1 = DayKey(20_261_201)
        let early = plan([card(owed: 800_000, billed: 800_000, today: dec1)], today: dec1)
        #expect(!early.contains { $0.id.hasSuffix(".soon") })
        #expect(early.contains { $0.id.hasSuffix(".due") })

        // On the due day itself nothing more can be scheduled for it.
        let dec3 = DayKey(20_261_203)
        let late = plan([card(owed: 800_000, billed: 800_000, today: dec3)], today: dec3)
        #expect(!late.contains { $0.id.hasSuffix(".due") })
    }

    @Test func settingsSwitchRemindersOff() {
        let cards = [card(owed: 800_000, billed: 800_000, today: nov28)]
        #expect(plan(cards, today: nov28, cardAlerts: false).isEmpty)

        let daily = plan(cards, today: nov28, cardAlerts: false, daily: true)
        #expect(daily.count == 1)
        #expect(daily[0].day == nil)
        #expect(daily[0].hour == 21 && daily[0].minute == 30)
    }
}

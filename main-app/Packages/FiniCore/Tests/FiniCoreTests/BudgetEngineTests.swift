import Foundation
import Testing
@testable import FiniCore

/// Whole rupees to paise.
private func rs(_ rupees: Int) -> Int { rupees * 100 }

@Suite struct BudgetEngineTests {
    let nov28 = DayKey(20_261_128)
    let salary = RuleSnapshot(
        kind: .income, amount: rs(80_000),
        recurrence: Recurrence(frequency: .monthly, start: DayKey(20_261_201))
    )
    let rent = RuleSnapshot(
        kind: .expense, amount: rs(20_000),
        recurrence: Recurrence(frequency: .monthly, start: DayKey(20_261_205))
    )

    private func input(
        today: DayKey, entries: [EntrySnapshot] = [], cards: [CardSnapshot] = [], personas: Set<UUID> = []
    ) -> BudgetInput {
        BudgetInput(
            openingBalance: rs(50_000), today: today, entries: entries,
            rules: [salary, rent], cards: cards, personaIDs: personas
        )
    }

    @Test func startsFromTheBankBalance() {
        let s = BudgetEngine.summary(input(today: nov28))
        #expect(s.cycle == Cycle(start: DayKey(20_261_101), end: DayKey(20_261_130)))
        #expect(s.bankBalance == rs(50_000))
        #expect(s.incomeExpected == 0)
        #expect(s.billsAhead == 0)
        #expect(s.left == rs(50_000))
        #expect(s.daysRemaining == 3)
        #expect(s.dailyAllowance == 1_666_666) // ₹16,666.66 a day
    }

    @Test func salaryAndRentPostWithoutMovingTheHeadline() {
        let salaryPosted = EntrySnapshot(kind: .income, amount: rs(80_000), day: DayKey(20_261_201), ruleID: salary.id)
        let rentPosted = EntrySnapshot(kind: .expense, amount: rs(20_000), day: DayKey(20_261_205), ruleID: rent.id)

        // 1 Dec: salary is in, rent is still ahead.
        let dec1 = BudgetEngine.summary(input(today: DayKey(20_261_201), entries: [salaryPosted]))
        #expect(dec1.bankBalance == rs(130_000))
        #expect(dec1.billsAhead == rs(20_000))
        #expect(dec1.left == rs(110_000))

        // 4 Dec: nothing changed.
        let dec4 = BudgetEngine.summary(input(today: DayKey(20_261_204), entries: [salaryPosted]))
        #expect(dec4.left == rs(110_000))

        // 5 Dec: rent has posted; it moved from "ahead" to the bank.
        let dec5 = BudgetEngine.summary(input(today: DayKey(20_261_205), entries: [salaryPosted, rentPosted]))
        #expect(dec5.bankBalance == rs(110_000))
        #expect(dec5.billsAhead == 0)
        #expect(dec5.left == rs(110_000))
        #expect(dec5.recurringThisCycle == rs(20_000))
        #expect(dec5.incomeThisCycle == rs(80_000))
    }

    @Test func expectedIncomeCountsBeforeItArrives() {
        // A cycle that starts on the 25th contains both the salary and the rent.
        var i = input(today: nov28)
        i.cycleStartDay = 25
        let s = BudgetEngine.summary(i)
        #expect(s.cycle == Cycle(start: DayKey(20_261_125), end: DayKey(20_261_224)))
        #expect(s.incomeExpected == rs(80_000))
        #expect(s.billsAhead == rs(20_000))
        #expect(s.left == rs(110_000))
    }

    @Test func pausedRulesAreNotProjected() {
        var paused = rent
        paused.isPaused = true
        let i = BudgetInput(openingBalance: rs(50_000), today: DayKey(20_261_201), rules: [paused])
        #expect(BudgetEngine.summary(i).billsAhead == 0)
    }

    @Test func anExpenseLowersTheHeadlineByMyShareHoweverItIsPaid() {
        let card = CardSnapshot(billingDay: 10, dueDay: 28, openingDay: nov28)
        let anu = UUID()
        let bo = UUID()
        let shares = [
            Share(personaID: nil, amount: rs(300)), Share(personaID: anu, amount: rs(300)),
            Share(personaID: bo, amount: rs(300)),
        ]
        let base = BudgetEngine.summary(input(today: nov28, cards: [card], personas: [anu, bo])).left

        let fromBank = EntrySnapshot(kind: .expense, amount: rs(900), day: nov28, shares: shares)
        let onCard = EntrySnapshot(kind: .expense, amount: rs(900), day: nov28, cardID: card.id, shares: shares)
        let byPersona = EntrySnapshot(kind: .expense, amount: rs(900), day: nov28, paidByPersonaID: anu, shares: shares)

        for entry in [fromBank, onCard, byPersona] {
            let s = BudgetEngine.summary(input(today: nov28, entries: [entry], cards: [card], personas: [anu, bo]))
            #expect(base - s.left == rs(300))
            #expect(s.spentThisCycle == rs(300))
            #expect(s.spentToday == rs(300))
        }
    }

    @Test func cardPaymentsAndSettlementsLeaveTheHeadlineAlone() {
        let card = CardSnapshot(billingDay: 10, dueDay: 28, openingOwed: rs(5_000), openingDay: nov28)
        let anu = UUID()
        let lent = EntrySnapshot(kind: .expense, amount: rs(600), day: nov28, shares: [
            Share(personaID: nil, amount: rs(300)), Share(personaID: anu, amount: rs(300)),
        ])
        let before = BudgetEngine.summary(input(today: nov28, entries: [lent], cards: [card], personas: [anu]))
        #expect(before.cardOwed == rs(5_000))
        #expect(before.owedToMe == rs(300))

        let payment = EntrySnapshot(kind: .cardPayment, amount: rs(2_000), day: nov28, cardID: card.id)
        let settle = EntrySnapshot(kind: .settlement, amount: rs(300), day: nov28, counterpartyID: anu, direction: .inflow)
        let after = BudgetEngine.summary(
            input(today: nov28, entries: [lent, payment, settle], cards: [card], personas: [anu])
        )
        #expect(after.left == before.left)
        #expect(after.cardOwed == rs(3_000))
        #expect(after.owedToMe == 0)
        #expect(after.bankBalance == before.bankBalance - rs(2_000) + rs(300))
    }

    @Test func futureDatedEntriesCountAsExpected() {
        let planned = EntrySnapshot(kind: .expense, amount: rs(1_000), day: DayKey(20_261_130))
        let gift = EntrySnapshot(kind: .income, amount: rs(500), day: DayKey(20_261_129))
        let nextCycle = EntrySnapshot(kind: .expense, amount: rs(9_999), day: DayKey(20_261_210))
        let s = BudgetEngine.summary(input(today: nov28, entries: [planned, gift, nextCycle]))
        #expect(s.bankBalance == rs(50_000))
        #expect(s.billsAhead == rs(1_000))
        #expect(s.incomeExpected == rs(500))
        #expect(s.left == rs(49_500))
        #expect(s.spentThisCycle == 0)
    }

    @Test func overspendingGivesNoAllowance() {
        let big = EntrySnapshot(kind: .expense, amount: rs(60_000), day: nov28)
        let s = BudgetEngine.summary(input(today: nov28, entries: [big]))
        #expect(s.left == -rs(10_000))
        #expect(s.dailyAllowance == 0)
    }

    @Test func spendIsGroupedByCategory() {
        let food = UUID()
        let entries = [
            EntrySnapshot(kind: .expense, amount: rs(450), day: nov28, categoryID: food),
            EntrySnapshot(kind: .expense, amount: rs(150), day: DayKey(20_261_127), categoryID: food),
            EntrySnapshot(kind: .expense, amount: rs(80), day: nov28),
            EntrySnapshot(kind: .expense, amount: rs(999), day: DayKey(20_261_031), categoryID: food), // last cycle
        ]
        let s = BudgetEngine.summary(input(today: nov28, entries: entries))
        #expect(s.spendByCategory[food] == rs(600))
        #expect(s.spendByCategory[nil] == rs(80))
        #expect(s.spentThisCycle == rs(680))
        #expect(s.spentToday == rs(530))
    }

    @Test func deletedPersonasDoNotCount() {
        let gone = UUID()
        let lent = EntrySnapshot(kind: .expense, amount: rs(600), day: nov28, shares: [
            Share(personaID: nil, amount: rs(300)), Share(personaID: gone, amount: rs(300)),
        ])
        let s = BudgetEngine.summary(input(today: nov28, entries: [lent], personas: []))
        #expect(s.owedToMe == 0)
        #expect(s.left == rs(49_400))
    }

    /// The end-to-end script from the plan, step by step.
    @Test func walkthroughScript() {
        let card = CardSnapshot(billingDay: 10, dueDay: 28, openingDay: nov28)
        let anu = UUID()
        let bo = UUID()
        let trip = UUID()
        var entries: [EntrySnapshot] = []

        func check(_ today: DayKey, bank: Int, headline: Int, _ comment: Comment) {
            let s = BudgetEngine.summary(input(today: today, entries: entries, cards: [card], personas: [anu, bo]))
            #expect(s.bankBalance == rs(bank), comment)
            #expect(s.left == rs(headline), comment)
        }

        check(nov28, bank: 50_000, headline: 50_000, "1 onboarding")

        entries.append(EntrySnapshot(kind: .expense, amount: rs(450), day: nov28))
        check(nov28, bank: 49_550, headline: 49_550, "2 lunch")

        entries.append(EntrySnapshot(kind: .expense, amount: rs(1_200), day: nov28, cardID: card.id))
        check(nov28, bank: 49_550, headline: 48_350, "3a card charge")

        entries.append(EntrySnapshot(kind: .cardPayment, amount: rs(1_200), day: nov28, cardID: card.id))
        check(nov28, bank: 48_350, headline: 48_350, "3b pay bill")

        entries.append(EntrySnapshot(
            kind: .expense, amount: rs(900), day: nov28,
            shares: SplitCalculator.equal(total: rs(900), participants: [nil, anu, bo], payer: nil)
        ))
        check(nov28, bank: 47_450, headline: 48_050, "4a split 900")

        entries.append(EntrySnapshot(kind: .settlement, amount: rs(300), day: nov28, counterpartyID: anu, direction: .inflow))
        check(nov28, bank: 47_750, headline: 48_050, "4b Anu settles")

        entries.append(EntrySnapshot(
            kind: .expense, amount: rs(600), day: nov28, tripID: trip,
            shares: SplitCalculator.equal(total: rs(600), participants: [nil, anu, bo], payer: nil)
        ))
        check(nov28, bank: 47_150, headline: 47_850, "5a trip, I pay 600")

        entries.append(EntrySnapshot(
            kind: .expense, amount: rs(1_500), day: nov28, tripID: trip, paidByPersonaID: anu,
            shares: SplitCalculator.equal(total: rs(1_500), participants: [nil, anu, bo], payer: anu)
        ))
        check(nov28, bank: 47_150, headline: 47_350, "5b trip, Anu pays 1,500")

        let balances = Ledger.personaBalances(entries: entries)
        #expect(balances[anu] == -rs(300))
        #expect(balances[bo] == rs(500))

        let tripSummary = TripSummarizer.summary(entries: entries.filter { $0.tripID == trip })
        #expect(tripSummary.total == rs(2_100))
        #expect(tripSummary.myShare == rs(700))

        entries.append(EntrySnapshot(kind: .income, amount: rs(80_000), day: DayKey(20_261_201), ruleID: salary.id))
        check(DayKey(20_261_201), bank: 127_150, headline: 107_350, "6 salary posted")

        entries.append(EntrySnapshot(kind: .expense, amount: rs(20_000), day: DayKey(20_261_205), ruleID: rent.id))
        check(DayKey(20_261_205), bank: 107_150, headline: 107_350, "6 rent posted")
    }
}

@Suite struct CardCycleTests {
    let nov28 = DayKey(20_261_128)

    @Test func billingDay31ClampsInFebruary() {
        #expect(CardCycle.cycleStart(onOrBefore: DayKey(20_270_215), billingDay: 31) == DayKey(20_270_131))
        #expect(CardCycle.cycleStart(onOrBefore: DayKey(20_270_228), billingDay: 31) == DayKey(20_270_228))
        #expect(CardCycle.cycleStart(onOrBefore: DayKey(20_270_330), billingDay: 31) == DayKey(20_270_228))
        #expect(CardCycle.cycleStart(onOrBefore: DayKey(20_270_331), billingDay: 31) == DayKey(20_270_331))
        #expect(CardCycle.nextCycleStart(after: DayKey(20_270_215), billingDay: 31) == DayKey(20_270_228))
        #expect(CardCycle.nextCycleStart(after: DayKey(20_270_228), billingDay: 31) == DayKey(20_270_331))
    }

    @Test func dueDateFollowsTheCycleStart() {
        #expect(CardCycle.dueDate(forCycleStart: DayKey(20_261_105), dueDay: 25) == DayKey(20_261_125))
        #expect(CardCycle.dueDate(forCycleStart: DayKey(20_261_120), dueDay: 3) == DayKey(20_261_203))
        #expect(CardCycle.dueDate(forCycleStart: DayKey(20_261_120), dueDay: 20) == DayKey(20_261_220))
        #expect(CardCycle.dueDate(forCycleStart: DayKey(20_261_220), dueDay: 3) == DayKey(20_270_103))
    }

    @Test func newCardWithABilledAmountIsDueStraightAway() {
        let card = CardSnapshot(
            limit: 5_000_000, billingDay: 20, dueDay: 3,
            openingOwed: 800_000, openingStatement: 800_000, openingDay: nov28
        )
        let status = CardCycle.status(card: card, entries: [], today: nov28)
        #expect(status.owed == 800_000)
        #expect(status.available == 4_200_000)
        #expect(status.cycleStart == DayKey(20_261_120))
        #expect(status.statementAmount == 800_000)
        #expect(status.remainingToPay == 800_000)
        #expect(status.dueDate == DayKey(20_261_203))
        #expect(status.daysUntilDue == 5)
        #expect(status.nextCycleStart == DayKey(20_261_220))
        #expect(status.daysUntilNextCycle == 22)
        #expect(!status.isOverdue)
    }

    @Test func partPaymentThenNextStatement() {
        let card = CardSnapshot(
            billingDay: 20, dueDay: 3, openingOwed: 800_000, openingStatement: 800_000, openingDay: nov28
        )
        let entries = [
            EntrySnapshot(kind: .cardPayment, amount: 300_000, day: DayKey(20_261_129), cardID: card.id),
            EntrySnapshot(kind: .expense, amount: 200_000, day: DayKey(20_261_201), cardID: card.id),
        ]

        let nov30 = CardCycle.status(card: card, entries: entries, today: DayKey(20_261_130))
        #expect(nov30.owed == 500_000)
        #expect(nov30.remainingToPay == 500_000)
        #expect(nov30.paidSinceStatement == 300_000)
        #expect(nov30.available == nil)

        // Past the due date with part still unpaid.
        let dec10 = CardCycle.status(card: card, entries: entries, today: DayKey(20_261_210))
        #expect(dec10.owed == 700_000)
        #expect(dec10.spentThisCycle == 200_000)
        #expect(dec10.remainingToPay == 500_000)
        #expect(dec10.daysUntilDue == -7)
        #expect(dec10.isOverdue)

        // A new cycle bills everything still owed.
        let dec20 = CardCycle.status(card: card, entries: entries, today: DayKey(20_261_220))
        #expect(dec20.cycleStart == DayKey(20_261_220))
        #expect(dec20.statementAmount == 700_000)
        #expect(dec20.paidSinceStatement == 0)
        #expect(dec20.remainingToPay == 700_000)
        #expect(dec20.spentThisCycle == 0)
        #expect(dec20.dueDate == DayKey(20_270_103))
    }

    @Test func payingInFullClearsTheStatement() {
        let card = CardSnapshot(billingDay: 10, dueDay: 28, openingDay: DayKey(20_261_101))
        let entries = [
            EntrySnapshot(kind: .expense, amount: 120_000, day: DayKey(20_261_105), cardID: card.id),
            EntrySnapshot(kind: .cardPayment, amount: 120_000, day: DayKey(20_261_112), cardID: card.id),
        ]
        let status = CardCycle.status(card: card, entries: entries, today: DayKey(20_261_115))
        #expect(status.statementAmount == 120_000)
        #expect(status.remainingToPay == 0)
        #expect(status.owed == 0)
    }

    @Test func someoneElsesExpenseNeverTouchesTheCard() {
        let card = CardSnapshot(billingDay: 10, dueDay: 28, openingDay: nov28)
        let e = EntrySnapshot(kind: .expense, amount: 50_000, day: nov28, cardID: card.id, paidByPersonaID: UUID())
        #expect(CardCycle.status(card: card, entries: [e], today: nov28).owed == 0)
    }
}

@Suite struct MoneyTests {
    let india = Locale(identifier: "en_IN")

    @Test func formatsWithIndianGrouping() {
        #expect(Money.format(minor: 5_000_000, currencyCode: "INR", locale: india) == "₹50,000")
        #expect(Money.format(minor: 10_715_000, currencyCode: "INR", locale: india) == "₹1,07,150")
        #expect(Money.format(minor: 4_955_050, currencyCode: "INR", locale: india) == "₹49,550.50")
        #expect(Money.format(minor: 45_000, currencyCode: "INR", locale: india, alwaysShowFraction: true) == "₹450.00")
    }

    @Test func currenciesHaveDifferentScales() {
        #expect(Money.scale(for: "INR") == 100)
        #expect(Money.scale(for: "JPY") == 1)
        #expect(Money.scale(for: "KWD") == 1_000)
        #expect(Money.minor(from: Decimal(string: "450.5")!, currencyCode: "INR") == 45_050)
        #expect(Money.decimal(minor: 45_050, currencyCode: "INR") == Decimal(string: "450.5")!)
        #expect(Money.symbol(for: "INR", locale: india) == "₹")
    }

    @Test func amountInputBuildsValidAmounts() {
        var input = AmountInput(fractionDigits: 2)
        #expect(input.minor == 0 && input.isEmpty)
        input.append(digit: 0)
        input.append(digit: 4)
        input.append(digit: 5)
        #expect(input.text == "45")
        #expect(input.minor == 4_500)
        input.appendDecimalPoint()
        input.appendDecimalPoint()
        input.append(digit: 5)
        #expect(input.text == "45.5")
        #expect(input.minor == 4_550)
        input.append(digit: 0)
        input.append(digit: 9) // third decimal is ignored
        #expect(input.text == "45.50")
        input.deleteLast()
        input.deleteLast()
        input.deleteLast()
        #expect(input.text == "45")
        input.clear()
        input.appendDecimalPoint()
        input.append(digit: 7)
        #expect(input.text == "0.7")
        #expect(input.minor == 70)
    }

    @Test func amountInputRoundTripsFromMinorUnits() {
        #expect(AmountInput(minor: 45_000, currencyCode: "INR").text == "450")
        #expect(AmountInput(minor: 45_050, currencyCode: "INR").text == "450.5")
        #expect(AmountInput(minor: 45_005, currencyCode: "INR").text == "450.05")
        #expect(AmountInput(minor: 0, currencyCode: "INR").text == "")
        #expect(AmountInput(minor: 500, currencyCode: "JPY").text == "500")
        #expect(AmountInput(minor: 45_050, currencyCode: "INR").minor == 45_050)
    }

    @Test func amountInputHasNoDecimalsForYen() {
        var input = AmountInput(fractionDigits: 0)
        input.append(digit: 5)
        input.appendDecimalPoint()
        input.append(digit: 0)
        #expect(input.text == "50")
        #expect(input.minor == 50)
    }
}

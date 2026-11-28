import Testing
@testable import FiniCore

@Suite struct RecurrenceTests {
    @Test func monthlyOnThe31stClampsInShortMonths() {
        let rule = Recurrence(frequency: .monthly, start: DayKey(20_260_131))
        let days = rule.occurrences(from: DayKey(20_260_101), through: DayKey(20_260_531))
        #expect(days == [20_260_131, 20_260_228, 20_260_331, 20_260_430, 20_260_531].map { DayKey($0) })
    }

    @Test func everyTwoWeeks() {
        let rule = Recurrence(frequency: .weekly, interval: 2, start: DayKey(20_261_128))
        let days = rule.occurrences(from: DayKey(20_261_128), through: DayKey(20_261_231))
        #expect(days == [20_261_128, 20_261_212, 20_261_226].map { DayKey($0) })
    }

    @Test func daily() {
        let rule = Recurrence(frequency: .daily, start: DayKey(20_261_128))
        let days = rule.occurrences(from: DayKey(20_261_130), through: DayKey(20_261_202))
        #expect(days == [20_261_130, 20_261_201, 20_261_202].map { DayKey($0) })
    }

    @Test func yearlyOnLeapDay() {
        let rule = Recurrence(frequency: .yearly, start: DayKey(20_280_229))
        let days = rule.occurrences(from: DayKey(20_280_101), through: DayKey(20_321_231))
        #expect(days == [20_280_229, 20_290_228, 20_300_228, 20_310_228, 20_320_229].map { DayKey($0) })
    }

    @Test func rangeEndsAreInclusive() {
        let rule = Recurrence(frequency: .monthly, start: DayKey(20_261_205))
        #expect(rule.occurrences(from: DayKey(20_261_205), through: DayKey(20_261_205)) == [DayKey(20_261_205)])
        #expect(rule.occurrences(from: DayKey(20_261_206), through: DayKey(20_270_104)).isEmpty)
        #expect(rule.occurrences(from: DayKey(20_261_206), through: DayKey(20_270_105)) == [DayKey(20_270_105)])
    }

    @Test func nothingBeforeTheStart() {
        let rule = Recurrence(frequency: .monthly, start: DayKey(20_261_201))
        #expect(rule.occurrences(from: DayKey(20_261_101), through: DayKey(20_261_130)).isEmpty)
        #expect(rule.occurrences(from: DayKey(20_260_101), through: DayKey(20_261_201)) == [DayKey(20_261_201)])
    }

    @Test func endDateIsRespected() {
        let rule = Recurrence(frequency: .weekly, start: DayKey(20_261_101), end: DayKey(20_261_115))
        let days = rule.occurrences(from: DayKey(20_261_101), through: DayKey(20_261_231))
        #expect(days == [20_261_101, 20_261_108, 20_261_115].map { DayKey($0) })
        #expect(rule.next(onOrAfter: DayKey(20_261_116)) == nil)
    }

    @Test func nextOccurrence() {
        let monthly = Recurrence(frequency: .monthly, start: DayKey(20_261_201))
        #expect(monthly.next(onOrAfter: DayKey(20_261_128)) == DayKey(20_261_201))
        #expect(monthly.next(onOrAfter: DayKey(20_261_201)) == DayKey(20_261_201))
        #expect(monthly.next(onOrAfter: DayKey(20_261_202)) == DayKey(20_270_101))
        let everyThreeMonths = Recurrence(frequency: .monthly, interval: 3, start: DayKey(20_260_115))
        #expect(everyThreeMonths.next(onOrAfter: DayKey(20_261_128)) == DayKey(20_270_115))
    }

    @Test func aLongGapPostsEveryDay() {
        let rule = Recurrence(frequency: .daily, start: DayKey(20_261_101))
        #expect(rule.occurrences(from: DayKey(20_261_119), through: DayKey(20_261_128)).count == 10)
    }
}

@Suite struct CycleTests {
    @Test func calendarMonth() {
        let cycle = CycleCalendar.cycle(containing: DayKey(20_261_128), startDay: 1)
        #expect(cycle.start == DayKey(20_261_101))
        #expect(cycle.end == DayKey(20_261_130))
        #expect(cycle.daysRemaining(from: DayKey(20_261_128)) == 3)
        #expect(cycle.length == 30)
    }

    @Test func paydayCycle() {
        let late = CycleCalendar.cycle(containing: DayKey(20_261_128), startDay: 25)
        #expect(late.start == DayKey(20_261_125))
        #expect(late.end == DayKey(20_261_224))

        let early = CycleCalendar.cycle(containing: DayKey(20_261_110), startDay: 25)
        #expect(early.start == DayKey(20_261_025))
        #expect(early.end == DayKey(20_261_124))
        #expect(early.daysRemaining(from: DayKey(20_261_110)) == 15)

        let acrossNewYear = CycleCalendar.cycle(containing: DayKey(20_270_105), startDay: 25)
        #expect(acrossNewYear.start == DayKey(20_261_225))
        #expect(acrossNewYear.end == DayKey(20_270_124))
    }

    @Test func startDayIsClamped() {
        let cycle = CycleCalendar.cycle(containing: DayKey(20_270_215), startDay: 31)
        #expect(cycle.start == DayKey(20_270_128))
        #expect(cycle.end == DayKey(20_270_227))
    }
}

import Foundation
import Testing
@testable import FiniCore

@Suite struct DayKeyTests {
    @Test func componentsRoundTrip() {
        let d = DayKey(year: 2026, month: 11, day: 28)
        #expect(d.value == 20_261_128)
        #expect(d.year == 2026 && d.month == 11 && d.day == 28)
        #expect(DayKey(ordinal: d.ordinal) == d)
        #expect(d.description == "2026-11-28")
    }

    @Test func clampsToMonthLength() {
        #expect(DayKey(year: 2027, month: 2, day: 31) == DayKey(20_270_228))
        #expect(DayKey(year: 2028, month: 2, day: 31) == DayKey(20_280_229))
        #expect(DayKey(year: 2026, month: 4, day: 31) == DayKey(20_260_430))
    }

    @Test func addingDaysCrossesMonthsAndYears() {
        #expect(DayKey(20_261_128).adding(days: 3) == DayKey(20_261_201))
        #expect(DayKey(20_261_231).adding(days: 1) == DayKey(20_270_101))
        #expect(DayKey(20_280_301).adding(days: -1) == DayKey(20_280_229))
        #expect(DayKey(20_261_128).days(until: DayKey(20_261_205)) == 7)
    }

    @Test func addingMonthsKeepsAnchorDay() {
        let jan31 = DayKey(20_260_131)
        #expect(jan31.adding(months: 1, anchorDay: 31) == DayKey(20_260_228))
        #expect(jan31.adding(months: 2, anchorDay: 31) == DayKey(20_260_331))
        #expect(jan31.adding(months: 12, anchorDay: 31) == DayKey(20_270_131))
        #expect(DayKey(20_260_115).adding(months: -2) == DayKey(20_251_115))
    }

    @Test func weekdayMatchesCalendar() {
        // 28 Nov 2026 is a Saturday, 22 Nov 2026 a Sunday.
        #expect(DayKey(20_261_128).weekday == 7)
        #expect(DayKey(20_261_122).weekday == 1)
        #expect(DayKey(19_700_101).weekday == 5)
        #expect(DayKey(20_261_128).startOfWeek() == DayKey(20_261_122))
        #expect(DayKey(20_261_128).startOfWeek(firstWeekday: 2) == DayKey(20_261_123))
        #expect(DayKey(20_261_122).startOfWeek(firstWeekday: 2) == DayKey(20_261_116))
        #expect(DayKey(20_261_123).startOfWeek(firstWeekday: 2) == DayKey(20_261_123))
    }

    @Test func dateConversionRoundTrips() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        let d = DayKey(20_261_128)
        #expect(DayKey(date: d.date(calendar: cal), calendar: cal) == d)
    }

    @Test func parsesIsoStrings() {
        #expect(DayKey(iso: "2026-12-05") == DayKey(20_261_205))
        #expect(DayKey(iso: "2026-02-30") == nil)
        #expect(DayKey(iso: "nonsense") == nil)
    }
}

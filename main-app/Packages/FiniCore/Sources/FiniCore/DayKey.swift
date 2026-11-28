import Foundation

/// A calendar day stored as `yyyymmdd` (for example `20261128`).
///
/// Entries are filed under a day, not an instant, so they never move to a
/// different day when the device changes time zone. All arithmetic is done
/// on the proleptic Gregorian calendar with integer maths.
public struct DayKey: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    public let value: Int

    public init(_ value: Int) {
        self.value = value
    }

    /// Builds a day, clamping `day` to the last day of the month (31 Feb → 28/29 Feb).
    public init(year: Int, month: Int, day: Int) {
        let clamped = min(max(day, 1), DayKey.daysInMonth(year: year, month: month))
        self.value = year * 10_000 + month * 100 + clamped
    }

    public var year: Int { value / 10_000 }
    public var month: Int { (value / 100) % 100 }
    public var day: Int { value % 100 }

    public var description: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    public static func < (lhs: DayKey, rhs: DayKey) -> Bool { lhs.value < rhs.value }

    // MARK: Arithmetic

    /// Days since 1970-01-01.
    public var ordinal: Int {
        DayKey.daysFromCivil(year: year, month: month, day: day)
    }

    public init(ordinal: Int) {
        let (y, m, d) = DayKey.civilFromDays(ordinal)
        self.value = y * 10_000 + m * 100 + d
    }

    public func adding(days: Int) -> DayKey {
        DayKey(ordinal: ordinal + days)
    }

    /// Moves by whole months, keeping `anchorDay` where the month is long enough.
    public func adding(months: Int, anchorDay: Int? = nil) -> DayKey {
        let zeroBased = (year * 12 + (month - 1)) + months
        let y = Int((Double(zeroBased) / 12).rounded(.down))
        let m = zeroBased - y * 12 + 1
        return DayKey(year: y, month: m, day: anchorDay ?? day)
    }

    /// Number of days from `self` to `other` (positive when `other` is later).
    public func days(until other: DayKey) -> Int {
        other.ordinal - ordinal
    }

    /// 1 = Sunday … 7 = Saturday, matching `Calendar`.
    public var weekday: Int {
        let z = ordinal
        let w = ((z % 7) + 11) % 7 // 1970-01-01 was a Thursday
        return w + 1
    }

    public var startOfMonth: DayKey { DayKey(year: year, month: month, day: 1) }

    public var endOfMonth: DayKey {
        DayKey(year: year, month: month, day: DayKey.daysInMonth(year: year, month: month))
    }

    /// The first day of this day's week. `firstWeekday` uses `Calendar`
    /// numbering (1 = Sunday, 2 = Monday).
    public func startOfWeek(firstWeekday: Int = 1) -> DayKey {
        adding(days: -((weekday - firstWeekday + 7) % 7))
    }

    public static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        default: return isLeap(year) ? 29 : 28
        }
    }

    public static func isLeap(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
    }

    // MARK: Date conversion

    public init(date: Date, calendar: Calendar = .current) {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        self.value = (c.year ?? 1970) * 10_000 + (c.month ?? 1) * 100 + (c.day ?? 1)
    }

    /// Noon on this day in the given calendar, which keeps it clear of DST edges.
    public func date(calendar: Calendar = .current) -> Date {
        var c = DateComponents()
        c.year = year
        c.month = month
        c.day = day
        c.hour = 12
        return calendar.date(from: c) ?? Date(timeIntervalSince1970: 0)
    }

    /// Parses `yyyy-MM-dd`.
    public init?(iso: String) {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]),
              (1...DayKey.daysInMonth(year: parts[0], month: parts[1])).contains(parts[2])
        else { return nil }
        self.value = parts[0] * 10_000 + parts[1] * 100 + parts[2]
    }

    // MARK: Civil-date algorithms (Howard Hinnant)

    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    private static func civilFromDays(_ days: Int) -> (Int, Int, Int) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (m <= 2 ? y + 1 : y, m, d)
    }
}

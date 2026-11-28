import Foundation

public enum Frequency: String, Codable, Sendable, CaseIterable {
    case daily, weekly, monthly, yearly
}

/// A repeating schedule anchored on its first occurrence.
///
/// Monthly and yearly schedules keep the start's day of month and clamp it in
/// shorter months, so a rule started on the 31st lands on 28/29 Feb and 30 Apr.
public struct Recurrence: Hashable, Sendable {
    public var frequency: Frequency
    public var interval: Int
    public var start: DayKey
    public var end: DayKey?

    public init(frequency: Frequency, interval: Int = 1, start: DayKey, end: DayKey? = nil) {
        self.frequency = frequency
        self.interval = max(interval, 1)
        self.start = start
        self.end = end
    }

    /// The n-th occurrence, counting the start as 0. Ignores `end`.
    public func occurrence(_ n: Int) -> DayKey {
        let step = max(interval, 1) * n
        switch frequency {
        case .daily: return start.adding(days: step)
        case .weekly: return start.adding(days: 7 * step)
        case .monthly: return start.adding(months: step, anchorDay: start.day)
        case .yearly: return start.adding(months: 12 * step, anchorDay: start.day)
        }
    }

    /// Every occurrence with `lower <= day <= upper`, also respecting `end`.
    public func occurrences(from lower: DayKey, through upper: DayKey) -> [DayKey] {
        let last = end.map { min($0, upper) } ?? upper
        guard last >= start, lower <= last else { return [] }
        var n = firstIndex(onOrAfter: lower)
        var result: [DayKey] = []
        while true {
            let day = occurrence(n)
            if day > last { break }
            result.append(day)
            n += 1
        }
        return result
    }

    /// The first occurrence on or after `day`, or `nil` once the schedule has ended.
    public func next(onOrAfter day: DayKey) -> DayKey? {
        let candidate = occurrence(firstIndex(onOrAfter: day))
        if let end, candidate > end { return nil }
        return candidate
    }

    private func firstIndex(onOrAfter lower: DayKey) -> Int {
        guard lower > start else { return 0 }
        let step = max(interval, 1)
        switch frequency {
        case .daily:
            return Recurrence.ceilDiv(start.days(until: lower), step)
        case .weekly:
            return Recurrence.ceilDiv(start.days(until: lower), 7 * step)
        case .monthly, .yearly:
            let monthStep = frequency == .monthly ? step : 12 * step
            let months = (lower.year - start.year) * 12 + (lower.month - start.month)
            var n = max(0, months / monthStep)
            while occurrence(n) < lower { n += 1 }
            return n
        }
    }

    private static func ceilDiv(_ a: Int, _ b: Int) -> Int {
        (a + b - 1) / b
    }
}

/// One budget period. `end` is the last day, inclusive.
public struct Cycle: Hashable, Sendable {
    public let start: DayKey
    public let end: DayKey

    public init(start: DayKey, end: DayKey) {
        self.start = start
        self.end = end
    }

    public func contains(_ day: DayKey) -> Bool { day >= start && day <= end }

    public var length: Int { start.days(until: end) + 1 }

    /// Days left including `day` itself; 0 once the cycle is over.
    public func daysRemaining(from day: DayKey) -> Int {
        max(0, day.days(until: end) + 1)
    }
}

public enum CycleCalendar {
    /// The budget cycle that contains `day`. `startDay` is clamped to 1–28 so
    /// every month has one.
    public static func cycle(containing day: DayKey, startDay: Int) -> Cycle {
        let s = min(max(startDay, 1), 28)
        let start: DayKey
        if day.day >= s {
            start = DayKey(year: day.year, month: day.month, day: s)
        } else {
            start = day.startOfMonth.adding(months: -1, anchorDay: s)
        }
        let next = start.startOfMonth.adding(months: 1, anchorDay: s)
        return Cycle(start: start, end: next.adding(days: -1))
    }
}

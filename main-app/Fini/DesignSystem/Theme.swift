import FiniCore
import SwiftUI

/// Colours, sizes and type used across the app.
/// Colours come from the asset catalog so each has a light and a dark value.
enum Theme {
    static let background = Color("Background")
    /// Sheets and full-height panels.
    static let surface = Color("Surface")
    /// Floating cards and raised rows.
    static let card = Color("Card")
    /// Chips, keypad keys and other small controls.
    static let chip = Color("Chip")
    static let textPrimary = Color("TextPrimary")
    static let textSecondary = Color("TextSecondary")
    static let textTertiary = Color("TextTertiary")
    static let separator = Color("Separator")
    static let accent = Color("AccentColor")
    static let positive = Color("Positive")
    static let warning = Color("Warning")

    enum Radius {
        static let floatingCard: CGFloat = 36
        static let row: CGFloat = 22
        static let control: CGFloat = 16
    }

    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    /// Widest a column of content gets on iPad and Mac.
    static let contentMaxWidth: CGFloat = 560
    /// Widest a floating card gets.
    static let floatingCardMaxWidth: CGFloat = 440
}

extension Color {
    /// A colour from a six-digit hex string such as `E5484D`.
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        let value = UInt32(cleaned, radix: 16) ?? 0x8A8A8E
        self.init(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

extension Font {
    /// Display numerals (the day number, amounts). Fixed size by design.
    static func display(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .default)
    }
}

extension EnvironmentValues {
    /// The user's currency (ISO code), set once at the root from the profile.
    @Entry var currencyCode: String = "USD"
}

// MARK: - Display helpers

extension DayKey {
    /// "Saturday"
    var weekdayName: String {
        date().formatted(.dateTime.weekday(.wide))
    }

    /// "SAT"
    var weekdayShort: String {
        date().formatted(.dateTime.weekday(.abbreviated)).uppercased()
    }

    /// "November 28"
    var monthAndDay: String {
        date().formatted(.dateTime.month(.wide).day())
    }

    /// "28 Nov"
    var shortDate: String {
        date().formatted(.dateTime.day().month(.abbreviated))
    }

    /// "Sat, 28 Nov"
    var mediumDate: String {
        date().formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    /// "28 Nov 2026"
    var fullDate: String {
        date().formatted(.dateTime.day().month(.abbreviated).year())
    }

    /// "Nov"
    var monthShort: String {
        date().formatted(.dateTime.month(.abbreviated))
    }

    /// "Today", "Yesterday", "Tomorrow", or a short date.
    func relativeLabel(today: DayKey) -> String {
        switch today.days(until: self) {
        case 0: return "Today"
        case -1: return "Yesterday"
        case 1: return "Tomorrow"
        default: return year == today.year ? mediumDate : "\(shortDate) \(year)"
        }
    }

    /// "today", "tomorrow", "in 5 days", "3 days ago".
    func distanceLabel(from today: DayKey) -> String {
        let days = today.days(until: self)
        switch days {
        case 0: return "today"
        case 1: return "tomorrow"
        case -1: return "yesterday"
        case 2...: return "in \(days) days"
        default: return "\(-days) days ago"
        }
    }
}

/// Currencies for pickers: the ones people most often travel with first.
enum CurrencyList {
    static let popular = [
        "USD", "EUR", "GBP", "AED", "SGD", "THB", "JPY", "AUD", "CAD", "CHF",
        "MYR", "IDR", "VND", "LKR", "NPR", "CNY", "HKD", "KRW", "TRY", "ZAR", "INR",
    ]

    static func popular(excluding home: String) -> [String] {
        popular.filter { $0 != home }
    }

    static func others(excluding home: String) -> [String] {
        Locale.commonISOCurrencyCodes.filter { $0 != home && !popular.contains($0) }
    }

    /// "USD · US Dollar"
    static func label(_ code: String) -> String {
        guard let name = Locale.current.localizedString(forCurrencyCode: code) else { return code }
        return "\(code) · \(name)"
    }
}

enum Ordinal {
    /// "1st", "22nd", "28th".
    static func string(_ number: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .ordinal
        return formatter.string(from: NSNumber(value: number)) ?? "\(number)"
    }
}

extension Recurrence {
    /// "Every day", "Weekly on Saturday", "Monthly on the 28th", "Yearly on 28 Nov".
    var summary: String {
        let weekday = start.weekdayName
        switch (frequency, interval) {
        case (.daily, 1): return "Every day"
        case (.daily, let n): return "Every \(n) days"
        case (.weekly, 1): return "Weekly on \(weekday)"
        case (.weekly, let n): return "Every \(n) weeks on \(weekday)"
        case (.monthly, 1): return "Monthly on the \(Ordinal.string(start.day))"
        case (.monthly, let n): return "Every \(n) months on the \(Ordinal.string(start.day))"
        case (.yearly, 1): return "Yearly on \(start.shortDate)"
        case (.yearly, let n): return "Every \(n) years on \(start.shortDate)"
        }
    }
}

extension Recurrence {
    /// A short form for tight rows: "Monthly", "Every 2 weeks".
    var shortSummary: String {
        guard interval > 1 else { return frequency.label }
        switch frequency {
        case .daily: return "Every \(interval) days"
        case .weekly: return "Every \(interval) weeks"
        case .monthly: return "Every \(interval) months"
        case .yearly: return "Every \(interval) years"
        }
    }
}

extension Frequency {
    var label: String {
        switch self {
        case .daily: "Daily"
        case .weekly: "Weekly"
        case .monthly: "Monthly"
        case .yearly: "Yearly"
        }
    }
}

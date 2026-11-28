import Foundation

/// Amounts are stored as whole minor units (paise, cents) in an `Int`.
/// `Money` converts between minor units, decimals and display strings.
public enum Money {
    private static let zeroDecimal: Set<String> = [
        "BIF", "CLP", "DJF", "GNF", "ISK", "JPY", "KMF", "KRW", "PYG", "RWF",
        "UGX", "UYI", "VND", "VUV", "XAF", "XOF", "XPF",
    ]
    private static let threeDecimal: Set<String> = ["BHD", "IQD", "JOD", "KWD", "LYD", "OMR", "TND"]

    /// How many digits follow the decimal point for a currency (INR 2, JPY 0, KWD 3).
    public static func fractionDigits(for currencyCode: String) -> Int {
        let code = currencyCode.uppercased()
        if zeroDecimal.contains(code) { return 0 }
        if threeDecimal.contains(code) { return 3 }
        return 2
    }

    /// Minor units in one major unit (100 for INR).
    public static func scale(for currencyCode: String) -> Int {
        (0..<fractionDigits(for: currencyCode)).reduce(1) { value, _ in value * 10 }
    }

    public static func decimal(minor: Int, currencyCode: String) -> Decimal {
        Decimal(minor) / Decimal(scale(for: currencyCode))
    }

    public static func minor(from decimal: Decimal, currencyCode: String) -> Int {
        var scaled = decimal * Decimal(scale(for: currencyCode))
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        return NSDecimalNumber(decimal: rounded).intValue
    }

    /// A display string such as `₹49,550` or `₹49,550.50`.
    /// Fraction digits are dropped when the amount is a whole number.
    public static func format(
        minor: Int,
        currencyCode: String,
        locale: Locale = .current,
        alwaysShowFraction: Bool = false
    ) -> String {
        let digits = fractionDigits(for: currencyCode)
        let isWhole = minor % scale(for: currencyCode) == 0
        let shown = (isWhole && !alwaysShowFraction) ? 0 : digits
        return decimal(minor: minor, currencyCode: currencyCode).formatted(
            .currency(code: currencyCode)
                .locale(locale)
                .precision(.fractionLength(shown))
        )
    }

    /// The currency symbol on its own (`₹`, `$`, `€`).
    public static func symbol(for currencyCode: String, locale: Locale = .current) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .currency
        formatter.currencyCode = currencyCode
        return formatter.currencySymbol ?? currencyCode
    }
}

/// The text behind a keypad-driven amount field.
/// It only ever holds a valid partial amount such as `""`, `"45"`, `"45."` or `"45.5"`.
public struct AmountInput: Equatable, Sendable {
    public private(set) var text: String
    public let fractionDigits: Int
    public static let maxWholeDigits = 9

    public init(fractionDigits: Int) {
        self.text = ""
        self.fractionDigits = fractionDigits
    }

    public init(minor: Int, currencyCode: String) {
        let digits = Money.fractionDigits(for: currencyCode)
        self.fractionDigits = digits
        let scale = Money.scale(for: currencyCode)
        let whole = minor / scale
        let fraction = minor % scale
        if minor <= 0 {
            self.text = ""
        } else if fraction == 0 || digits == 0 {
            self.text = String(whole)
        } else {
            var f = String(fraction)
            f = String(repeating: "0", count: digits - f.count) + f
            while f.hasSuffix("0") { f.removeLast() }
            self.text = "\(whole).\(f)"
        }
    }

    public var isEmpty: Bool { text.isEmpty }

    public mutating func append(digit: Int) {
        guard (0...9).contains(digit) else { return }
        if let dot = text.firstIndex(of: ".") {
            let typed = text.distance(from: dot, to: text.endIndex) - 1
            guard typed < fractionDigits else { return }
            text.append(String(digit))
        } else {
            if text == "0" {
                text = String(digit)
            } else {
                guard text.count < AmountInput.maxWholeDigits else { return }
                text.append(String(digit))
            }
        }
    }

    public mutating func appendDecimalPoint() {
        guard fractionDigits > 0, !text.contains(".") else { return }
        text = text.isEmpty ? "0." : text + "."
    }

    public mutating func deleteLast() {
        guard !text.isEmpty else { return }
        text.removeLast()
        if text == "0" { text = "" }
    }

    public mutating func clear() { text = "" }

    /// The value in minor units.
    public var minor: Int {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        let whole = Int(parts.first ?? "") ?? 0
        var fraction = parts.count > 1 ? String(parts[1]) : ""
        fraction += String(repeating: "0", count: max(0, fractionDigits - fraction.count))
        let scale = (0..<fractionDigits).reduce(1) { value, _ in value * 10 }
        return whole * scale + (Int(fraction) ?? 0)
    }
}

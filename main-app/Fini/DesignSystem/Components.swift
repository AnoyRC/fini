import FiniCore
import SwiftUI

// MARK: - Amount text

/// An amount whose digits roll when the value changes.
struct AmountText: View {
    let minor: Int
    var size: CGFloat = 44
    var weight: Font.Weight = .bold
    var color: Color = Theme.textPrimary
    var showsSign: Bool = false

    @Environment(\.currencyCode) private var currency

    var body: some View {
        Text(text)
            .font(.display(size, weight: weight))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .contentTransition(.numericText(value: Double(minor)))
            .animation(.snappy(duration: 0.35), value: minor)
            .accessibilityLabel(text)
    }

    private var text: String {
        let formatted = Money.format(minor: abs(minor), currencyCode: currency)
        if minor < 0 { return "−\(formatted)" }
        return showsSign ? "+\(formatted)" : formatted
    }
}

extension View {
    /// Formats minor units in the user's currency. Use inside a view body.
    func money(_ minor: Int, _ currency: String) -> String {
        let formatted = Money.format(minor: abs(minor), currencyCode: currency)
        return minor < 0 ? "−\(formatted)" : formatted
    }
}

// MARK: - Buttons

/// A round floating button, as in the bottom bar.
struct CircleButton: View {
    let symbol: String
    var size: CGFloat = 52
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Circle())
        .accessibilityLabel(label)
    }
}

/// The full-width action at the bottom of a sheet ("Add", "Save").
struct PrimaryButton: View {
    let title: String
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .foregroundStyle(isEnabled ? Theme.textPrimary : Theme.textTertiary)
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .background(Theme.chip, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
    }
}

/// A small pill button, e.g. "Today" in the calendar card.
struct PillButton: View {
    let title: String
    var symbol: String?
    var tint: Color = Theme.textSecondary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol {
                    Image(systemName: symbol).font(.footnote.weight(.semibold))
                }
                if !title.isEmpty {
                    Text(title).font(.subheadline.weight(.medium))
                }
            }
            .foregroundStyle(tint)
            .padding(.horizontal, title.isEmpty ? 0 : 14)
            .frame(minWidth: 36, minHeight: 36)
            .background(Theme.chip, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Chips

/// A capsule in the add sheet's chip row: an icon, a label, and a state.
struct Chip: View {
    let symbol: String
    let title: String
    /// Highlighted once the user has set something other than the default.
    var isActive: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.footnote.weight(.semibold))
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundStyle(isActive ? Theme.textPrimary : Theme.textSecondary)
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(Theme.chip, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// The type switch at the top of a sheet ("Expense | Income").
struct SegmentedPill<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                let isSelected = option.value == selection
                Button {
                    withAnimation(.snappy(duration: 0.25)) { selection = option.value }
                } label: {
                    Text(option.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(isSelected ? Theme.textPrimary : Theme.textTertiary)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.chip)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}

// MARK: - Rows

/// A round icon badge: a category symbol or a persona's emoji/initial.
struct IconBadge: View {
    var symbol: String?
    var text: String?
    var color: Color = Theme.textSecondary
    var size: CGFloat = 40

    var body: some View {
        ZStack {
            Circle().fill(color.opacity(0.18))
            if let text, !text.isEmpty {
                Text(text)
                    .font(.system(size: size * 0.45, weight: .semibold))
                    .foregroundStyle(color)
            } else if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(color)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

extension Persona {
    /// Emoji if one is set, otherwise the first letter of the name.
    var badgeText: String {
        if !emoji.isEmpty { return emoji }
        return name.first.map { String($0).uppercased() } ?? "?"
    }

    var color: Color { Color(hex: colorHex) }
}

extension SpendCategory {
    var color: Color { Color(hex: colorHex) }
}

/// A settings-style row: icon, title, optional detail text, optional trailing view.
struct ListRow<Trailing: View>: View {
    let symbol: String
    let title: String
    var subtitle: String?
    var tint: Color = Theme.textSecondary
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(tint)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Theme.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer(minLength: Theme.Space.s)
            trailing()
        }
        .padding(.vertical, 14)
        .contentShape(Rectangle())
    }
}

extension ListRow where Trailing == EmptyView {
    init(symbol: String, title: String, subtitle: String? = nil, tint: Color = Theme.textSecondary) {
        self.init(symbol: symbol, title: title, subtitle: subtitle, tint: tint) { EmptyView() }
    }
}

struct Chevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Theme.textTertiary)
    }
}

/// The small outlined "Pro" tag.
struct ProBadge: View {
    var text: String = "Pro"

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color(hex: "3E9BFF"))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .overlay(Capsule().stroke(Color(hex: "3E9BFF").opacity(0.7), lineWidth: 1))
    }
}

/// A small uppercase label above a group of content.
struct SectionLabel: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.caption.weight(.semibold))
            .tracking(0.8)
            .foregroundStyle(Theme.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A rounded panel that groups rows.
struct Panel<Content: View>: View {
    var padding: CGFloat = Theme.Space.l
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .padding(.horizontal, padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
    }
}

struct RowDivider: View {
    var body: some View {
        Rectangle().fill(Theme.separator).frame(height: 1)
    }
}

/// Shown where a list has nothing in it yet.
struct EmptyState: View {
    let symbol: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: Theme.Space.m) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
            Text(title)
                .font(.headline)
                .foregroundStyle(Theme.textPrimary)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                PillButton(title: actionTitle, symbol: "plus", tint: Theme.textPrimary, action: action)
                    .padding(.top, Theme.Space.xs)
            }
        }
        .padding(.horizontal, Theme.Space.xl)
        .padding(.vertical, Theme.Space.xxl)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Keypad

/// The numeric keypad for typing an amount.
struct Keypad: View {
    @Binding var input: AmountInput
    @State private var taps = 0

    private let rows: [[String]] = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], [".", "0", "⌫"]]

    var body: some View {
        VStack(spacing: 8) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(row, id: \.self) { key in
                        keyButton(key)
                    }
                }
            }
        }
        .sensoryFeedback(.selection, trigger: taps)
    }

    @ViewBuilder
    private func keyButton(_ key: String) -> some View {
        let isDisabled = key == "." && input.fractionDigits == 0
        Button {
            press(key)
        } label: {
            Group {
                if key == "⌫" {
                    Image(systemName: "delete.left")
                } else {
                    Text(key)
                }
            }
            .font(.title2.weight(.medium))
            .foregroundStyle(isDisabled ? Theme.textTertiary : Theme.textPrimary)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(Theme.chip, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .accessibilityLabel(key == "⌫" ? "Delete" : (key == "." ? "Decimal point" : key))
    }

    private func press(_ key: String) {
        taps += 1
        switch key {
        case "⌫": input.deleteLast()
        case ".": input.appendDecimalPoint()
        default:
            if let digit = Int(key) { input.append(digit: digit) }
        }
    }
}

extension AmountInput {
    /// Applies a key typed on a hardware keyboard. Returns false if it wasn't an amount key.
    mutating func handle(character: Character) -> Bool {
        if let digit = character.wholeNumberValue, character.isASCII {
            append(digit: digit)
            return true
        }
        if character == "." || character == "," {
            appendDecimalPoint()
            return true
        }
        return false
    }
}

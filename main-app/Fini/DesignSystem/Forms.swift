import FiniCore
import SwiftUI

/// Reading and writing amounts in plain text fields.
enum Amounts {
    /// Reads a typed amount ("450", "450.5", "450,5") into minor units.
    static func parse(_ text: String, currency: String) -> Int {
        let cleaned = text
            .replacingOccurrences(of: ",", with: ".")
            .filter { $0.isNumber || $0 == "." }
        guard let value = Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX")) else { return 0 }
        return max(0, Money.minor(from: value, currencyCode: currency))
    }

    /// The text to prefill a field with ("" for zero).
    static func text(minor: Int, currency: String) -> String {
        AmountInput(minor: minor, currencyCode: currency).text
    }
}

/// The frame shared by the small edit sheets: a title, a close button,
/// scrolling fields, and one action at the bottom.
struct SheetScaffold<Content: View>: View {
    let title: String
    var saveTitle: String = "Save"
    var canSave: Bool = true
    var onSave: (() -> Void)?
    @ViewBuilder var content: () -> Content

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(Theme.textPrimary)
                HStack {
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 32, height: 32)
                            .background(Theme.chip, in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Close")
                }
            }
            .padding(.horizontal, Theme.Space.l)
            .padding(.top, Theme.Space.l)
            .padding(.bottom, Theme.Space.m)

            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.l, content: content)
                    .padding(.horizontal, Theme.Space.l)
                    .padding(.bottom, Theme.Space.l)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)

            if let onSave {
                PrimaryButton(title: saveTitle, isEnabled: canSave) {
                    onSave()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .padding(.horizontal, Theme.Space.l)
                .padding(.bottom, Theme.Space.l)
            }
        }
        .background(Theme.surface.ignoresSafeArea())
        .presentationBackground(Theme.surface)
        .presentationCornerRadius(Theme.Radius.floatingCard)
        .presentationDragIndicator(.hidden)
        #if os(macOS)
        .frame(width: 440, height: 640)
        #endif
    }
}

/// A rounded group of fields inside a sheet.
struct FieldGroup<Content: View>: View {
    var footer: String?
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            VStack(spacing: 0, content: content)
                .padding(.horizontal, Theme.Space.l)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, Theme.Space.s)
            }
        }
    }
}

/// A labelled line in a field group.
struct FieldRow<Field: View>: View {
    let title: String
    @ViewBuilder var field: () -> Field

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            Text(title)
                .font(.body)
                .foregroundStyle(Theme.textSecondary)
                .layoutPriority(1)
            Spacer(minLength: Theme.Space.s)
            field()
        }
        .frame(minHeight: 52)
    }
}

struct TextFieldRow: View {
    let title: String
    var placeholder: String = ""
    @Binding var text: String

    @FocusState private var isFocused: Bool

    var body: some View {
        FieldRow(title: title) {
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .font(.body.weight(.medium))
                .foregroundStyle(Theme.textPrimary)
                .focused($isFocused)
        }
        .contentShape(Rectangle())
        .onTapGesture { isFocused = true }
    }
}

/// An amount typed with the number pad, shown with the currency symbol.
/// Tapping anywhere on the row starts editing.
struct AmountFieldRow: View {
    let title: String
    @Binding var text: String
    /// Set to show another currency's symbol (a forex amount, say).
    var currencyCode: String?

    @Environment(\.currencyCode) private var currency
    @FocusState private var isFocused: Bool

    var body: some View {
        FieldRow(title: title) {
            HStack(spacing: 3) {
                Text(Money.symbol(for: currencyCode ?? currency))
                    .foregroundStyle(text.isEmpty ? Theme.textTertiary : Theme.textPrimary)
                TextField("0", text: $text)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: 12)
                    .focused($isFocused)
                    #if os(iOS)
                    .keyboardType(.decimalPad)
                    #endif
            }
            .font(.body.weight(.medium))
            .foregroundStyle(Theme.textPrimary)
        }
        .contentShape(Rectangle())
        .onTapGesture { isFocused = true }
    }
}

/// A date, edited with the system date picker.
struct DayFieldRow: View {
    let title: String
    @Binding var day: DayKey

    var body: some View {
        FieldRow(title: title) {
            DatePicker(
                title,
                selection: Binding(get: { day.date() }, set: { day = DayKey(date: $0) }),
                displayedComponents: .date
            )
            .labelsHidden()
        }
    }
}

/// A day of the month (1st–31st).
struct DayOfMonthRow: View {
    let title: String
    @Binding var value: Int
    var range: ClosedRange<Int> = 1...31

    var body: some View {
        FieldRow(title: title) {
            Picker(title, selection: $value) {
                ForEach(Array(range), id: \.self) { day in
                    Text(Ordinal.string(day)).tag(day)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .tint(Theme.textPrimary)
        }
    }
}

struct ToggleRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        FieldRow(title: title) {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .tint(Theme.positive)
        }
    }
}

/// A destructive text button at the foot of a sheet or screen.
struct DestructiveButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(role: .destructive, action: action) {
            Text(title)
                .font(.body.weight(.medium))
                .foregroundStyle(Theme.accent)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// A request to open the entry editor from a screen outside Home.
struct EditorRequest: Identifiable {
    let id = UUID()
    let mode: EntryEditorMode
}

/// A big figure with a label, used at the top of detail screens.
struct BigStat: View {
    let label: String
    let minor: Int
    var color: Color = Theme.textPrimary
    var caption: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            SectionLabel(text: label)
            AmountText(minor: minor, size: 40, color: color)
            if let caption {
                Text(caption)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, Theme.Space.s)
    }
}

/// A small titled figure in a row of stats.
struct StatTile: View {
    let title: String
    let value: String
    var tint: Color = Theme.textPrimary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(Theme.textTertiary)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// A thin progress bar.
struct MeterBar: View {
    /// 0…1; values outside are clamped.
    let fraction: Double
    var tint: Color = Theme.accent

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.chip)
                Capsule()
                    .fill(tint)
                    .frame(width: max(0, min(1, fraction)) * proxy.size.width)
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

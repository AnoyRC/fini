import FiniCore
import SwiftData
import SwiftUI

/// Describes what one unit of a foreign currency worked out to, from two real
/// amounts. It is only ever shown to the user; nothing is calculated from it.
enum RateText {
    /// "₹84.00 per $1", or nil when either amount is missing.
    static func perUnit(homeMinor: Int, foreignMinor: Int, home: String, foreign: String) -> String? {
        guard homeMinor > 0, foreignMinor > 0 else { return nil }
        let homeScale = Money.scale(for: home)
        let foreignScale = Money.scale(for: foreign)
        let homePerForeign = (Double(homeMinor) / Double(homeScale)) / (Double(foreignMinor) / Double(foreignScale))
        let perUnitMinor = Int((homePerForeign * Double(homeScale)).rounded())
        let one = Money.format(minor: foreignScale, currencyCode: foreign)
        let price = Money.format(minor: perUnitMinor, currencyCode: home, alwaysShowFraction: true)
        return "\(price) per \(one)"
    }
}

/// Replaces an estimated amount with what really moved: the salary that
/// landed, or what a foreign purchase was finally charged.
struct ConfirmAmountSheet: View {
    let entry: LedgerEntry

    @Environment(FiniStore.self) private var store
    @Environment(\.currencyCode) private var currency

    @State private var amountText = ""
    @State private var didLoad = false

    private var isIncome: Bool { entry.kind == .income }
    private var amountMinor: Int { Amounts.parse(amountText, currency: currency) }

    var body: some View {
        SheetScaffold(
            title: isIncome ? "What landed?" : "What was charged?",
            saveTitle: "Confirm",
            canSave: amountMinor > 0,
            onSave: { store.confirm(entry, amountMinor: amountMinor) }
        ) {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title.isEmpty ? (isIncome ? "Income" : "Expense") : entry.title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(summary)
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.Space.s)

            FieldGroup(footer: footer) {
                AmountFieldRow(title: isIncome ? "Landed in your bank" : "Actually charged", text: $amountText)
            }
        }
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            amountText = Amounts.text(minor: entry.amountMinor, currency: currency)
        }
    }

    private var summary: String {
        var parts = [entry.day.mediumDate]
        if let foreign = entry.foreignAmountMinor, let code = entry.foreignCurrencyCode {
            parts.append(Money.format(minor: foreign, currencyCode: code))
        }
        parts.append("estimated \(money(entry.amountMinor, currency))")
        return parts.joined(separator: " · ")
    }

    private var footer: String {
        var lines: [String] = []
        if let foreign = entry.foreignAmountMinor, let code = entry.foreignCurrencyCode,
           let rate = RateText.perUnit(homeMinor: amountMinor, foreignMinor: foreign, home: currency, foreign: code) {
            lines.append("That works out to \(rate), charges included.")
        }
        if isIncome, entry.recurringRule?.isVariable == true {
            lines.append("fini will use this figure as next time's estimate.")
        } else if !isIncome {
            lines.append("Enter the amount from your statement once it shows up.")
        }
        return lines.joined(separator: " ")
    }
}

/// Every amount still waiting to be confirmed.
struct PendingConfirmationsSheet: View {
    @Environment(Today.self) private var today

    @Query(filter: LedgerEntry.live, sort: \LedgerEntry.dayKey) private var entries: [LedgerEntry]
    @State private var confirming: LedgerEntry?

    var body: some View {
        let pending = entries.filter { $0.isEstimate && $0.dayKey <= today.key.value }

        SheetScaffold(title: "To confirm") {
            if pending.isEmpty {
                EmptyState(
                    symbol: "checkmark.circle",
                    title: "All confirmed",
                    message: "Every amount matches what really moved."
                )
            } else {
                Text("These were added as estimates. Tap one to enter the real amount.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, Theme.Space.s)
                FieldGroup {
                    ForEach(pending) { entry in
                        Button {
                            confirming = entry
                        } label: {
                            EntryRow(entry: entry, showsDay: true)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if entry.id != pending.last?.id { RowDivider() }
                    }
                }
            }
        }
        .sheet(item: $confirming) { entry in
            ConfirmAmountSheet(entry: entry)
        }
    }
}

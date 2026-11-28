import FiniCore
import SwiftData
import SwiftUI

/// A trip's forex at a glance: what's in hand, what it cost, and the two
/// things you can do with it.
struct ForexPanel: View {
    let status: ForexStatus
    let foreignCode: String
    let onBuy: () -> Void
    let onConvert: () -> Void

    @Environment(\.currencyCode) private var currency

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionLabel(text: "Forex").padding(.top, Theme.Space.s)
            Panel {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("In hand")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Theme.textTertiary)
                        Text(Money.format(minor: status.balanceForeign, currencyCode: foreignCode))
                            .font(.display(30, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(status.balanceForeign < 0 ? Theme.accent : Theme.textPrimary)
                            .contentTransition(.numericText(value: Double(status.balanceForeign)))
                    }
                    Spacer()
                    if status.balanceForeign > 0 {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("Cost you")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Theme.textTertiary)
                            Text(money(status.bookValue, currency))
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(Theme.textPrimary)
                        }
                    }
                }
                .padding(.top, 14)

                if !history.isEmpty {
                    Text(history)
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, Theme.Space.s)
                }

                HStack(spacing: Theme.Space.s) {
                    PillButton(title: "Buy forex", symbol: "plus", tint: Theme.textPrimary, action: onBuy)
                    if status.balanceForeign > 0 {
                        PillButton(title: "Convert back", symbol: "arrow.uturn.backward", tint: Theme.textPrimary, action: onConvert)
                    }
                }
                .padding(.vertical, 14)
            }
            Text("Forex is kept apart from what\u{2019}s left this month. Buying it takes the money out of your bank; spending it doesn\u{2019}t count a second time.")
                .font(.footnote)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .animation(.snappy, value: status)
    }

    private var history: String {
        var lines: [String] = []
        if status.boughtForeign > 0 {
            var line = "Bought \(Money.format(minor: status.boughtForeign, currencyCode: foreignCode)) for \(money(status.cost, currency))"
            if let rate = RateText.perUnit(
                homeMinor: status.cost, foreignMinor: status.boughtForeign, home: currency, foreign: foreignCode
            ) {
                line += ", which is \(rate) with charges"
            }
            lines.append(line + ".")
        } else {
            lines.append("No forex bought for this trip yet.")
        }
        if status.spentForeign > 0 {
            lines.append("Spent \(Money.format(minor: status.spentForeign, currencyCode: foreignCode)).")
        }
        if status.convertedForeign > 0 {
            lines.append("Converted \(Money.format(minor: status.convertedForeign, currencyCode: foreignCode)) back for \(money(status.received, currency)).")
        }
        return lines.joined(separator: " ")
    }
}

/// Records a forex purchase from the two amounts that really moved.
struct BuyForexSheet: View {
    let trip: Trip
    let foreignCode: String

    @Environment(FiniStore.self) private var store
    @Environment(Today.self) private var today
    @Environment(\.currencyCode) private var currency

    @State private var paidText = ""
    @State private var receivedText = ""
    @State private var day = DayKey(date: .now)
    @State private var didLoad = false

    private var paidMinor: Int { Amounts.parse(paidText, currency: currency) }
    private var receivedMinor: Int { Amounts.parse(receivedText, currency: foreignCode) }

    var body: some View {
        SheetScaffold(
            title: "Buy forex",
            saveTitle: "Record purchase",
            canSave: paidMinor > 0 && receivedMinor > 0,
            onSave: {
                store.buyForex(for: trip, paidMinor: paidMinor, receivedForeignMinor: receivedMinor, day: day)
            }
        ) {
            FieldGroup(footer: footer) {
                AmountFieldRow(title: "You paid", text: $paidText)
                RowDivider()
                AmountFieldRow(title: "You received", text: $receivedText, currencyCode: foreignCode)
                RowDivider()
                DayFieldRow(title: "On", day: $day)
            }
            Text("Enter everything that left your bank, fees included, and the \(foreignCode) you actually got. fini never applies a rate of its own.")
                .font(.footnote)
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, Theme.Space.s)
        }
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            day = today.key
        }
    }

    private var footer: String {
        guard let rate = RateText.perUnit(
            homeMinor: paidMinor, foreignMinor: receivedMinor, home: currency, foreign: foreignCode
        ) else {
            return "The amount you pay comes out of your bank and out of what\u{2019}s left this month."
        }
        return "That\u{2019}s \(rate), charges included. \(money(paidMinor, currency)) comes out of your bank and out of what\u{2019}s left this month."
    }
}

/// Records converting leftover forex back into home currency.
struct ConvertForexSheet: View {
    let trip: Trip
    let status: ForexStatus
    let foreignCode: String

    @Environment(FiniStore.self) private var store
    @Environment(Today.self) private var today
    @Environment(\.currencyCode) private var currency

    @State private var soldText = ""
    @State private var receivedText = ""
    @State private var day = DayKey(date: .now)
    @State private var didLoad = false

    private var soldMinor: Int { Amounts.parse(soldText, currency: foreignCode) }
    private var receivedMinor: Int { Amounts.parse(receivedText, currency: currency) }

    var body: some View {
        SheetScaffold(
            title: "Convert back",
            saveTitle: "Record",
            canSave: soldMinor > 0 && soldMinor <= status.balanceForeign && receivedMinor > 0,
            onSave: {
                store.convertForexBack(for: trip, foreignMinor: soldMinor, receivedMinor: receivedMinor, day: day)
            }
        ) {
            FieldGroup(footer: footer) {
                AmountFieldRow(title: "Forex you gave", text: $soldText, currencyCode: foreignCode)
                RowDivider()
                AmountFieldRow(title: "You received", text: $receivedText)
                RowDivider()
                DayFieldRow(title: "On", day: $day)
            }
        }
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            day = today.key
            soldText = Amounts.text(minor: max(status.balanceForeign, 0), currency: foreignCode)
        }
    }

    private var footer: String {
        if soldMinor > status.balanceForeign {
            return "This trip only holds \(Money.format(minor: max(status.balanceForeign, 0), currencyCode: foreignCode))."
        }
        var lines = ["What you receive goes into your bank and back into what\u{2019}s left this month."]
        let cost = Forex.bookValue(of: soldMinor, balanceForeign: status.balanceForeign, bookValue: status.bookValue)
        if soldMinor > 0, receivedMinor > 0, cost > 0 {
            let difference = receivedMinor - cost
            if difference < 0 {
                lines.append("That forex cost you \(money(cost, currency)), so the round trip lost \(money(-difference, currency)).")
            } else if difference > 0 {
                lines.append("That forex cost you \(money(cost, currency)), so you came out \(money(difference, currency)) ahead.")
            }
        }
        return lines.joined(separator: " ")
    }
}

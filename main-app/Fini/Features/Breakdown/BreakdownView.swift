import Charts
import FiniCore
import SwiftData
import SwiftUI

/// Where the money went: the headline worked out line by line, then spending
/// by category and by day for a budget cycle.
struct BreakdownView: View {
    @Environment(Today.self) private var today
    @Environment(\.currencyCode) private var currency

    @Query(filter: Profile.live) private var profiles: [Profile]
    @Query(filter: LedgerEntry.live, sort: \LedgerEntry.createdAt, order: .reverse) private var entries: [LedgerEntry]
    @Query(filter: RecurringRule.live) private var rules: [RecurringRule]
    @Query(filter: CreditCard.live) private var cards: [CreditCard]
    @Query(filter: Persona.live) private var personas: [Persona]
    @Query(filter: SpendCategory.live, sort: \SpendCategory.sortOrder) private var categories: [SpendCategory]

    /// 0 = the current cycle, -1 = the one before, and so on.
    @State private var cycleOffset = 0

    private struct Slice: Identifiable {
        let id: String
        let name: String
        let symbol: String
        let color: Color
        let amount: Int
    }

    var body: some View {
        let summary = Calc.budget(
            profile: profiles.first, entries: entries, rules: rules, cards: cards,
            personas: personas, today: today.key
        )
        let cycle = shownCycle(current: summary.cycle)
        let lastDay = min(cycle.end, today.key)
        let cycleEntries = entries.filter { $0.kind == .expense && $0.day >= cycle.start && $0.day <= lastDay }
        let slices = slices(for: cycleEntries)
        let total = slices.reduce(0) { $0 + $1.amount }

        ScreenScroll {
            if cycleOffset == 0 {
                headline(summary)
                if summary.forexHeld > 0 {
                    Text("Forex you hold on trips cost \(money(summary.forexHeld, currency)). It's kept apart and isn't counted in what's left.")
                        .font(.footnote)
                        .foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            cyclePicker(cycle)

            BigStat(
                label: "Spent",
                minor: total,
                caption: cycleOffset == 0 ? "\(summary.daysRemaining) days left in this cycle" : nil
            )

            if slices.isEmpty {
                EmptyState(
                    symbol: "chart.pie",
                    title: "Nothing spent",
                    message: "Expenses you log in this period show up here by category."
                )
            } else {
                Chart(slices) { slice in
                    SectorMark(
                        angle: .value("Amount", slice.amount),
                        innerRadius: .ratio(0.64),
                        angularInset: 2
                    )
                    .cornerRadius(5)
                    .foregroundStyle(slice.color)
                }
                .chartLegend(.hidden)
                .frame(height: 200)
                .padding(.vertical, Theme.Space.s)
                .accessibilityLabel("Spending by category")

                Panel {
                    ForEach(slices) { slice in
                        VStack(spacing: 8) {
                            HStack(spacing: Theme.Space.m) {
                                IconBadge(symbol: slice.symbol, color: slice.color, size: 36)
                                Text(slice.name)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(Theme.textPrimary)
                                Spacer()
                                VStack(alignment: .trailing, spacing: 1) {
                                    Text(money(slice.amount, currency))
                                        .font(.body.weight(.semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(Theme.textPrimary)
                                    Text("\(percent(slice.amount, of: total))%")
                                        .font(.caption)
                                        .foregroundStyle(Theme.textTertiary)
                                }
                            }
                            MeterBar(fraction: total > 0 ? Double(slice.amount) / Double(total) : 0, tint: slice.color)
                        }
                        .padding(.vertical, 12)
                        if slice.id != slices.last?.id { RowDivider() }
                    }
                }

                SectionLabel(text: "By day").padding(.top, Theme.Space.s)
                dayChart(cycle: cycle, entries: cycleEntries)
            }
        }
        .navigationTitle("Breakdown")
    }

    // MARK: Headline

    private func headline(_ summary: BudgetSummary) -> some View {
        Panel {
            line("In bank", summary.bankBalance, signed: false)
            if summary.cardOwed != 0 { line("Owed on cards", -summary.cardOwed) }
            if summary.owedToMe != 0 { line("People owe you", summary.owedToMe) }
            if summary.iOwe != 0 { line("You owe people", -summary.iOwe) }
            if summary.incomeExpected != 0 { line("Income still to come", summary.incomeExpected) }
            if summary.billsAhead != 0 { line("Bills still to come", -summary.billsAhead) }
            RowDivider()
            HStack {
                Text("Left this month")
                    .font(.headline)
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                AmountText(minor: summary.left, size: 22, color: summary.left < 0 ? Theme.accent : Theme.textPrimary)
            }
            .padding(.vertical, 14)
        }
    }

    private func line(_ title: String, _ minor: Int, signed: Bool = true) -> some View {
        HStack {
            Text(title)
                .font(.body)
                .foregroundStyle(Theme.textSecondary)
            Spacer()
            Text(minor < 0 || !signed ? money(minor, currency) : "+\(money(minor, currency))")
                .font(.body.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(Theme.textPrimary)
        }
        .padding(.vertical, 11)
    }

    // MARK: Cycle

    private func shownCycle(current: Cycle) -> Cycle {
        guard cycleOffset != 0 else { return current }
        let startDay = profiles.first?.cycleStartDay ?? 1
        let anchor = current.start.adding(months: cycleOffset, anchorDay: startDay)
        return CycleCalendar.cycle(containing: anchor, startDay: startDay)
    }

    private func cyclePicker(_ cycle: Cycle) -> some View {
        HStack {
            PillButton(title: "", symbol: "chevron.left") {
                withAnimation(.snappy) { cycleOffset -= 1 }
            }
            .accessibilityLabel("Previous period")
            Spacer()
            Text("\(cycle.start.shortDate) – \(cycle.end.shortDate)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.textPrimary)
                .contentTransition(.numericText())
            Spacer()
            PillButton(title: "", symbol: "chevron.right") {
                withAnimation(.snappy) { cycleOffset = min(0, cycleOffset + 1) }
            }
            .opacity(cycleOffset == 0 ? 0.3 : 1)
            .disabled(cycleOffset == 0)
            .accessibilityLabel("Next period")
        }
        .padding(.top, Theme.Space.s)
    }

    // MARK: Data

    private func slices(for cycleEntries: [LedgerEntry]) -> [Slice] {
        var totals: [UUID?: Int] = [:]
        for entry in cycleEntries {
            totals[entry.category?.id, default: 0] += entry.snapshot.myShare
        }
        let byID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
        return totals
            .filter { $0.value > 0 }
            .map { id, amount -> Slice in
                if let id, let category = byID[id] {
                    return Slice(id: id.uuidString, name: category.name, symbol: category.symbol, color: category.color, amount: amount)
                }
                return Slice(id: "none", name: "No category", symbol: "circle.dashed", color: Theme.textSecondary, amount: amount)
            }
            .sorted { $0.amount > $1.amount }
    }

    private func percent(_ amount: Int, of total: Int) -> Int {
        total > 0 ? Int((Double(amount) / Double(total) * 100).rounded()) : 0
    }

    private func dayChart(cycle: Cycle, entries cycleEntries: [LedgerEntry]) -> some View {
        var totals: [Int: Int] = [:]
        for entry in cycleEntries {
            totals[entry.dayKey, default: 0] += entry.snapshot.myShare
        }
        let scale = Double(Money.scale(for: currency))
        let days = (0..<cycle.length).map { cycle.start.adding(days: $0) }
        return Chart(days, id: \.self) { day in
            BarMark(
                x: .value("Day", day.date(), unit: .day),
                y: .value("Spent", Double(totals[day.value] ?? 0) / scale)
            )
            .cornerRadius(3)
            .foregroundStyle(day == today.key ? Theme.accent : Theme.textSecondary)
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                AxisValueLabel(format: .dateTime.day().month(.abbreviated))
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { _ in
                AxisGridLine().foregroundStyle(Theme.separator)
                AxisValueLabel()
            }
        }
        .frame(height: 160)
        .padding(Theme.Space.l)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .accessibilityLabel("Spending by day")
    }
}

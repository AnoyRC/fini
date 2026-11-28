import FiniCore
import SwiftData
import SwiftUI

/// What the rule form opens with.
enum RuleFormRequest: Identifiable {
    case new(EntryKind)
    case edit(RecurringRule)

    var id: String {
        switch self {
        case .new(let kind): "new-\(kind.rawValue)"
        case .edit(let rule): rule.id.uuidString
        }
    }
}

/// Income and bills that repeat. fini posts each one on its day.
struct RecurringView: View {
    @Environment(FiniStore.self) private var store
    @Environment(Today.self) private var today
    @Environment(\.currencyCode) private var currency

    @Query(filter: RecurringRule.live, sort: \RecurringRule.createdAt) private var rules: [RecurringRule]
    @State private var form: RuleFormRequest?

    var body: some View {
        let income = rules.filter { $0.kind == .income }
        let bills = rules.filter { $0.kind == .expense }

        ScreenScroll {
            if rules.isEmpty {
                EmptyState(
                    symbol: "repeat",
                    title: "Nothing repeats yet",
                    message: "Add your salary, rent and subscriptions once. fini logs them for you on the day.",
                    actionTitle: "Add income",
                    action: { form = .new(.income) }
                )
            } else {
                HStack(spacing: Theme.Space.s) {
                    StatTile(
                        title: "Income a month",
                        value: money(monthlyTotal(income), currency),
                        tint: Theme.positive
                    )
                    StatTile(title: "Bills a month", value: money(monthlyTotal(bills), currency))
                }

                section("Income", rules: income, addTitle: "Add income") { form = .new(.income) }
                section("Bills", rules: bills, addTitle: "Add a bill") { form = .new(.expense) }
            }
        }
        .navigationTitle("Recurring & income")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Income", systemImage: "arrow.down.left") { form = .new(.income) }
                    Button("Bill", systemImage: "arrow.up.right") { form = .new(.expense) }
                } label: {
                    Label("Add", systemImage: "plus")
                }
            }
        }
        .sheet(item: $form) { request in
            switch request {
            case .new(let kind): RuleFormSheet(rule: nil, kind: kind)
            case .edit(let rule): RuleFormSheet(rule: rule, kind: rule.kind)
            }
        }
    }

    @ViewBuilder
    private func section(
        _ title: String, rules: [RecurringRule], addTitle: String, add: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionLabel(text: title)
                .padding(.top, Theme.Space.s)
            Panel {
                ForEach(rules) { rule in
                    Button {
                        form = .edit(rule)
                    } label: {
                        RuleRow(rule: rule, today: today.key)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(rule.isPaused ? "Resume" : "Pause", systemImage: rule.isPaused ? "play" : "pause") {
                            store.setPaused(rule, !rule.isPaused)
                        }
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            store.deleteRule(rule)
                        }
                    }
                    RowDivider()
                }
                Button(action: add) {
                    ListRow(symbol: "plus", title: addTitle)
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// A rough per-month figure across different frequencies.
    private func monthlyTotal(_ rules: [RecurringRule]) -> Int {
        let total = rules.filter { !$0.isPaused }.reduce(0.0) { sum, rule in
            let amount = Double(rule.amountMinor)
            let every = Double(max(rule.interval, 1))
            switch rule.frequency {
            case .daily: return sum + amount * 30.44 / every
            case .weekly: return sum + amount * 4.348 / every
            case .monthly: return sum + amount / every
            case .yearly: return sum + amount / (12 * every)
            }
        }
        return Int(total.rounded())
    }
}

struct RuleRow: View {
    let rule: RecurringRule
    let today: DayKey

    @Environment(\.currencyCode) private var currency

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            IconBadge(
                symbol: rule.category?.symbol ?? (rule.kind == .income ? "arrow.down.left" : "arrow.up.right"),
                color: rule.category?.color ?? (rule.kind == .income ? Theme.positive : Theme.textSecondary),
                size: 40
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(rule.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: Theme.Space.s)
            Text("\(rule.isVariable ? "≈ " : "")\(rule.kind == .income ? "+" : "")\(money(rule.amountMinor, currency))")
                .font(.body.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(rule.kind == .income ? Theme.positive : Theme.textPrimary)
        }
        .padding(.vertical, 12)
        .opacity(rule.isPaused ? 0.5 : 1)
        .contentShape(Rectangle())
    }

    private var detail: String {
        if rule.isPaused { return "Paused · \(rule.recurrence.shortSummary)" }
        var parts = [rule.recurrence.shortSummary]
        if rule.isVariable { parts.append("varies") }
        if let next = rule.recurrence.next(onOrAfter: today.adding(days: 1)) {
            parts.append("next \(next.shortDate)")
        } else {
            parts.append("ended")
        }
        if let card = rule.card { parts.append(card.name) }
        return parts.joined(separator: " · ")
    }
}

/// Creates or edits a recurring rule.
struct RuleFormSheet: View {
    let rule: RecurringRule?

    @Environment(FiniStore.self) private var store
    @Environment(Today.self) private var today
    @Environment(\.currencyCode) private var currency
    @Environment(\.dismiss) private var dismiss

    @Query(filter: SpendCategory.live, sort: \SpendCategory.sortOrder) private var categories: [SpendCategory]
    @Query(filter: CreditCard.live, sort: \CreditCard.createdAt) private var cards: [CreditCard]

    @State private var kind: EntryKind
    @State private var title = ""
    @State private var amountText = ""
    @State private var frequency: Frequency = .monthly
    @State private var interval = 1
    @State private var start = DayKey(date: .now)
    @State private var hasEnd = false
    @State private var end = DayKey(date: .now)
    @State private var category: SpendCategory?
    @State private var card: CreditCard?
    @State private var isPaused = false
    @State private var isVariable = false
    @State private var didLoad = false

    init(rule: RecurringRule?, kind: EntryKind) {
        self.rule = rule
        self._kind = State(initialValue: kind)
    }

    private var amountMinor: Int { Amounts.parse(amountText, currency: currency) }

    private var recurrence: Recurrence {
        Recurrence(frequency: frequency, interval: interval, start: start, end: hasEnd ? end : nil)
    }

    var body: some View {
        SheetScaffold(
            title: sheetTitle,
            saveTitle: rule == nil ? "Add" : "Save",
            canSave: amountMinor > 0 && !title.trimmingCharacters(in: .whitespaces).isEmpty,
            onSave: save
        ) {
            FieldGroup {
                TextFieldRow(title: "Name", placeholder: kind == .income ? "Salary" : "Rent", text: $title)
                RowDivider()
                AmountFieldRow(title: isVariable ? "Usual amount" : "Amount", text: $amountText)
            }

            FieldGroup(footer: isVariable
                ? "On the day, fini adds the usual amount as an estimate and asks you to confirm what really \(kind == .income ? "landed" : "was charged"). The confirmed figure becomes the next estimate."
                : "Turn this on for a salary paid in another currency, or any amount that differs each time.") {
                ToggleRow(title: "Amount changes each time", isOn: $isVariable)
            }

            FieldGroup(footer: scheduleNote) {
                FieldRow(title: "Repeats") {
                    Picker("Repeats", selection: $frequency) {
                        ForEach(Frequency.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .tint(Theme.textPrimary)
                }
                RowDivider()
                FieldRow(title: "Every") {
                    Stepper(value: $interval, in: 1...12) {
                        Text(intervalLabel)
                            .font(.body.weight(.medium))
                            .foregroundStyle(Theme.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                RowDivider()
                DayFieldRow(title: rule == nil ? "First on" : "Schedule from", day: $start)
                RowDivider()
                ToggleRow(title: "Ends", isOn: $hasEnd)
                if hasEnd {
                    RowDivider()
                    DayFieldRow(title: "Last on", day: $end)
                }
            }

            FieldGroup {
                FieldRow(title: "Category") {
                    Picker("Category", selection: $category) {
                        Text("None").tag(SpendCategory?.none)
                        ForEach(categories.filter { $0.kind == kind }) { option in
                            Label(option.name, systemImage: option.symbol).tag(Optional(option))
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .tint(Theme.textPrimary)
                }
                if kind == .expense {
                    RowDivider()
                    FieldRow(title: "Paid with") {
                        Picker("Paid with", selection: $card) {
                            Text("Bank").tag(CreditCard?.none)
                            ForEach(cards) { option in
                                Text(option.name).tag(Optional(option))
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .tint(Theme.textPrimary)
                    }
                }
            }

            if let rule {
                FieldGroup(footer: "While paused, nothing is added. Days that pass are skipped, not caught up.") {
                    ToggleRow(title: "Paused", isOn: $isPaused)
                }
                DestructiveButton(title: "Delete") {
                    store.deleteRule(rule)
                    dismiss()
                }
            }
        }
        .onAppear(perform: load)
    }

    private var sheetTitle: String {
        if rule != nil { return kind == .income ? "Edit income" : "Edit bill" }
        return kind == .income ? "New income" : "New bill"
    }

    private var intervalLabel: String {
        let unit: String
        switch frequency {
        case .daily: unit = "day"
        case .weekly: unit = "week"
        case .monthly: unit = "month"
        case .yearly: unit = "year"
        }
        return interval == 1 ? "1 \(unit)" : "\(interval) \(unit)s"
    }

    /// Explains what the schedule will do, including any entries it adds straight away.
    private var scheduleNote: String {
        var note = recurrence.summary + "."
        guard rule == nil else { return note }
        let backdated = recurrence.occurrences(from: start, through: today.key).count
        if backdated == 1 {
            note += " Starts \(start.relativeLabel(today: today.key).lowercased()), so one entry is added now."
        } else if backdated > 1 {
            note += " It starts in the past, so \(backdated) entries are added now."
        } else {
            note += " fini adds it for you on the day."
        }
        return note
    }

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        if let rule {
            title = rule.title
            amountText = Amounts.text(minor: rule.amountMinor, currency: currency)
            frequency = rule.frequency
            interval = rule.interval
            start = DayKey(rule.startDayKey)
            hasEnd = rule.endDayKey != nil
            end = rule.endDayKey.map { DayKey($0) } ?? today.key.adding(months: 12)
            category = rule.category
            card = rule.card
            isPaused = rule.isPaused
            isVariable = rule.isVariable
        } else {
            // Default to the first of next month so nothing is back-dated by accident.
            start = today.key.startOfMonth.adding(months: 1)
            end = start.adding(months: 12)
        }
    }

    private func save() {
        let endDay = hasEnd ? max(end, start) : nil
        if let rule {
            store.updateRule(rule) {
                $0.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                $0.amountMinor = amountMinor
                $0.frequencyRaw = frequency.rawValue
                $0.interval = interval
                $0.startDayKey = start.value
                $0.endDayKey = endDay?.value
                $0.category = category
                $0.card = card
                $0.isPaused = isPaused
                $0.isVariable = isVariable
            }
        } else {
            store.addRule(
                title: title, kind: kind, amountMinor: amountMinor, frequency: frequency, interval: interval,
                start: start, end: endDay, category: category, card: card, isVariable: isVariable
            )
        }
        RecurringPoster(store: store).run(today: today.key)
        NotificationScheduler.shared.refresh(store: store, today: today.key)
    }
}

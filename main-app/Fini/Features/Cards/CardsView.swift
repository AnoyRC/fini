import FiniCore
import SwiftData
import SwiftUI

/// The user's credit cards: what's owed, what's left of the limit, and when
/// the bill is due.
struct CardsView: View {
    @Environment(Today.self) private var today
    @Environment(\.currencyCode) private var currency

    @Query(filter: CreditCard.live, sort: \CreditCard.createdAt) private var cards: [CreditCard]
    @Query(filter: LedgerEntry.live) private var entries: [LedgerEntry]

    @State private var showsNewCard = false

    var body: some View {
        ScreenScroll {
            if cards.isEmpty {
                EmptyState(
                    symbol: "creditcard",
                    title: "No cards yet",
                    message: "Add a credit card to track what you owe on it and get a reminder before the bill is due.",
                    actionTitle: "Add a card",
                    action: { showsNewCard = true }
                )
            } else {
                let statuses = cards.map { ($0, Calc.cardStatus($0, entries: entries, today: today.key)) }
                BigStat(
                    label: "Owed on cards",
                    minor: statuses.reduce(0) { $0 + $1.1.owed },
                    caption: dueCaption(statuses.map(\.1))
                )
                ForEach(statuses, id: \.0.id) { card, status in
                    NavigationLink(value: card) {
                        CardTile(card: card, status: status, today: today.key)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .navigationTitle("Cards")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add a card", systemImage: "plus") { showsNewCard = true }
            }
        }
        .navigationDestination(for: CreditCard.self) { card in
            CardDetailView(card: card)
        }
        .sheet(isPresented: $showsNewCard) {
            CardFormSheet(card: nil)
        }
    }

    private func dueCaption(_ statuses: [CardStatus]) -> String? {
        let due = statuses.reduce(0) { $0 + $1.remainingToPay }
        guard due > 0 else { return "Nothing due right now" }
        return "\(money(due, currency)) billed and still to pay"
    }
}

/// One card in the list, drawn as a card.
struct CardTile: View {
    let card: CreditCard
    let status: CardStatus
    let today: DayKey

    @Environment(\.currencyCode) private var currency

    var body: some View {
        let tint = Color(hex: card.colorHex)
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack {
                Image(systemName: "creditcard.fill")
                    .foregroundStyle(tint)
                Text(card.name)
                    .font(.headline)
                    .foregroundStyle(Theme.textPrimary)
                if !card.last4.isEmpty {
                    Text("•• \(card.last4)")
                        .font(.subheadline)
                        .foregroundStyle(Theme.textTertiary)
                }
                Spacer()
                Chevron()
            }

            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(status.available != nil ? "Left to spend" : "Owed")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.textTertiary)
                    Text(money(status.available ?? status.owed, currency))
                        .font(.display(28, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle((status.available ?? 1) < 0 ? Theme.accent : Theme.textPrimary)
                }
                Spacer()
                if status.available != nil {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Owed")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Theme.textTertiary)
                        Text(money(status.owed, currency))
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.textPrimary)
                    }
                }
            }

            if let limit = card.limitMinor, limit > 0 {
                MeterBar(fraction: Double(max(status.owed, 0)) / Double(limit), tint: tint)
            }

            Text(footnote)
                .font(.footnote.weight(.medium))
                .foregroundStyle(footnoteColor)
        }
        .padding(Theme.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
    }

    private var footnote: String {
        if status.remainingToPay > 0 {
            if status.daysUntilDue < 0 {
                return "\(money(status.remainingToPay, currency)) overdue since \(status.dueDate.shortDate)"
            }
            return "\(money(status.remainingToPay, currency)) due \(status.dueDate.distanceLabel(from: today)) · \(status.dueDate.shortDate)"
        }
        return "New billing cycle \(status.nextCycleStart.distanceLabel(from: today)) · \(status.nextCycleStart.shortDate)"
    }

    private var footnoteColor: Color {
        guard status.remainingToPay > 0 else { return Theme.textSecondary }
        return status.daysUntilDue <= 3 ? Theme.accent : Theme.warning
    }
}

/// One card in full: figures, the bill, and what was charged to it.
struct CardDetailView: View {
    let card: CreditCard

    @Environment(FiniStore.self) private var store
    @Environment(Today.self) private var today
    @Environment(\.currencyCode) private var currency
    @Environment(\.dismiss) private var dismiss

    @Query(filter: LedgerEntry.live, sort: \LedgerEntry.dayKey, order: .reverse) private var entries: [LedgerEntry]

    @State private var showsPay = false
    @State private var showsEdit = false
    @State private var editor: EditorRequest?

    var body: some View {
        let status = Calc.cardStatus(card, entries: entries, today: today.key)
        let mine = entries.filter { $0.card?.id == card.id }
        let thisCycle = mine.filter { $0.day >= status.cycleStart }
        let earlier = mine.filter { $0.day < status.cycleStart }.prefix(40)

        ScreenScroll {
            BigStat(
                label: "Owed",
                minor: status.owed,
                caption: status.available.map { "\(money($0, currency)) left of \(money(card.limitMinor ?? 0, currency))" }
            )

            if let limit = card.limitMinor, limit > 0 {
                MeterBar(fraction: Double(max(status.owed, 0)) / Double(limit), tint: Color(hex: card.colorHex))
            }

            billPanel(status)

            HStack(spacing: Theme.Space.s) {
                StatTile(title: "This cycle", value: money(status.spentThisCycle, currency))
                StatTile(title: "Cycle started", value: status.cycleStart.shortDate)
                StatTile(title: "Next cycle", value: status.nextCycleStart.shortDate)
            }

            PrimaryButton(title: "Pay bill", isEnabled: status.owed > 0) { showsPay = true }

            entrySection("This billing cycle", Array(thisCycle), emptyText: "Nothing charged since \(status.cycleStart.shortDate).")
            if !earlier.isEmpty {
                entrySection("Earlier", Array(earlier), emptyText: "")
            }
        }
        .navigationTitle(card.name)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Edit", systemImage: "pencil") { showsEdit = true }
            }
        }
        .sheet(isPresented: $showsPay) {
            PayCardSheet(card: card, status: status)
        }
        .sheet(isPresented: $showsEdit) {
            CardFormSheet(card: card) { dismiss() }
        }
        .sheet(item: $editor) { request in
            EntryEditorView(mode: request.mode)
        }
    }

    private func billPanel(_ status: CardStatus) -> some View {
        Panel {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bill to pay")
                        .font(.body)
                        .foregroundStyle(Theme.textSecondary)
                    Text(billNote(status))
                        .font(.footnote)
                        .foregroundStyle(status.isOverdue ? Theme.accent : Theme.textTertiary)
                }
                Spacer()
                Text(money(status.remainingToPay, currency))
                    .font(.title3.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(status.remainingToPay > 0 ? Theme.textPrimary : Theme.textTertiary)
            }
            .padding(.vertical, 14)
        }
    }

    private func billNote(_ status: CardStatus) -> String {
        guard status.remainingToPay > 0 else {
            return status.statementAmount > 0 ? "Paid in full" : "Nothing billed yet"
        }
        if status.daysUntilDue < 0 { return "Overdue since \(status.dueDate.shortDate)" }
        let paid = status.paidSinceStatement > 0 ? " · \(money(status.paidSinceStatement, currency)) paid" : ""
        return "Due \(status.dueDate.distanceLabel(from: today.key)), \(status.dueDate.shortDate)\(paid)"
    }

    @ViewBuilder
    private func entrySection(_ title: String, _ list: [LedgerEntry], emptyText: String) -> some View {
        SectionLabel(text: title).padding(.top, Theme.Space.s)
        if list.isEmpty {
            Text(emptyText)
                .font(.subheadline)
                .foregroundStyle(Theme.textTertiary)
        } else {
            Panel {
                ForEach(list) { entry in
                    EntryRow(entry: entry, showsDay: true)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if entry.kind == .expense { editor = EditorRequest(mode: .edit(entry)) }
                        }
                        .contextMenu {
                            Button("Delete", systemImage: "trash", role: .destructive) {
                                store.deleteEntry(entry)
                                NotificationScheduler.shared.refresh(store: store, today: today.key)
                            }
                        }
                    if entry.id != list.last?.id { RowDivider() }
                }
            }
        }
    }
}

/// Adds or edits a card.
struct CardFormSheet: View {
    let card: CreditCard?
    var onDelete: () -> Void = {}

    @Environment(FiniStore.self) private var store
    @Environment(Today.self) private var today
    @Environment(\.currencyCode) private var currency
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var last4 = ""
    @State private var limitText = ""
    @State private var billingDay = 1
    @State private var dueDay = 20
    @State private var owedText = ""
    @State private var billedText = ""
    @State private var confirmsDelete = false
    @State private var didLoad = false

    var body: some View {
        SheetScaffold(
            title: card == nil ? "New card" : "Edit card",
            saveTitle: card == nil ? "Add card" : "Save",
            canSave: !name.trimmingCharacters(in: .whitespaces).isEmpty,
            onSave: save
        ) {
            FieldGroup {
                TextFieldRow(title: "Name", placeholder: "HDFC Regalia", text: $name)
                RowDivider()
                TextFieldRow(title: "Last 4 digits", placeholder: "Optional", text: $last4)
                RowDivider()
                AmountFieldRow(title: "Credit limit", text: $limitText)
            }

            FieldGroup(footer: "The billing day is when a new cycle starts and the bill for the last one is ready. The due day is when that bill must be paid.") {
                DayOfMonthRow(title: "Billing day", value: $billingDay)
                RowDivider()
                DayOfMonthRow(title: "Payment due day", value: $dueDay)
            }

            FieldGroup(footer: card == nil
                ? "If part of what you owe has already been billed, enter it so fini can remind you before it's due."
                : "These are the amounts from when you added the card. Charges and payments since are counted on top.") {
                AmountFieldRow(title: card == nil ? "Owed right now" : "Owed when added", text: $owedText)
                RowDivider()
                AmountFieldRow(title: "Of that, already billed", text: $billedText)
            }

            if card != nil {
                DestructiveButton(title: "Delete card") { confirmsDelete = true }
            }
        }
        .onAppear(perform: load)
        .onChange(of: last4) { _, newValue in
            let digits = String(newValue.filter(\.isNumber).prefix(4))
            if digits != newValue { last4 = digits }
        }
        .confirmationDialog(
            "Delete this card?",
            isPresented: $confirmsDelete,
            titleVisibility: .visible
        ) {
            Button("Delete card", role: .destructive) {
                if let card { store.deleteCard(card) }
                NotificationScheduler.shared.refresh(store: store, today: today.key)
                dismiss()
                onDelete()
            }
        } message: {
            Text("What's owed on it stops counting against what you have left. Entries charged to it stay in your history.")
        }
    }

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        guard let card else { return }
        name = card.name
        last4 = card.last4
        limitText = card.limitMinor.map { Amounts.text(minor: $0, currency: currency) } ?? ""
        billingDay = card.billingDay
        dueDay = card.dueDay
        owedText = Amounts.text(minor: card.openingOwedMinor, currency: currency)
        billedText = Amounts.text(minor: card.openingStatementMinor, currency: currency)
    }

    private func save() {
        let limit = Amounts.parse(limitText, currency: currency)
        let owed = Amounts.parse(owedText, currency: currency)
        let billed = Amounts.parse(billedText, currency: currency)

        if let card {
            store.updateCard(card) {
                $0.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                $0.last4 = last4
                $0.limitMinor = limit > 0 ? limit : nil
                $0.billingDay = billingDay
                $0.dueDay = dueDay
                $0.openingOwedMinor = owed
                $0.openingStatementMinor = billed
            }
            NotificationScheduler.shared.refresh(store: store, today: today.key)
        } else {
            let count = store.liveCards().count
            store.addCard(
                name: name, last4: last4, limitMinor: limit > 0 ? limit : nil,
                billingDay: billingDay, dueDay: dueDay,
                owedMinor: owed, billedMinor: billed, today: today.key,
                colorHex: Palette.next(count + 3)
            )
            // The first card is when bill reminders become useful, so ask now.
            let store = store
            let day = today.key
            Task {
                _ = await NotificationScheduler.requestPermission()
                NotificationScheduler.shared.refresh(store: store, today: day)
            }
        }
    }
}

/// Records a payment towards a card's bill.
struct PayCardSheet: View {
    let card: CreditCard
    let status: CardStatus

    @Environment(FiniStore.self) private var store
    @Environment(Today.self) private var today
    @Environment(\.currencyCode) private var currency

    @State private var amountText = ""
    @State private var day = DayKey(date: .now)
    @State private var didLoad = false

    private var amountMinor: Int { Amounts.parse(amountText, currency: currency) }

    var body: some View {
        SheetScaffold(
            title: "Pay \(card.name)",
            saveTitle: "Record payment",
            canSave: amountMinor > 0,
            onSave: {
                store.payCard(card, amountMinor: amountMinor, day: day)
                NotificationScheduler.shared.refresh(store: store, today: today.key)
            }
        ) {
            FieldGroup(footer: "This takes the amount out of your bank balance and off what you owe on the card. What you have left this month doesn't change.") {
                AmountFieldRow(title: "Amount", text: $amountText)
                RowDivider()
                DayFieldRow(title: "Paid on", day: $day)
            }

            HStack(spacing: Theme.Space.s) {
                if status.remainingToPay > 0 {
                    PillButton(title: "Bill · \(money(status.remainingToPay, currency))", tint: Theme.textPrimary) {
                        amountText = Amounts.text(minor: status.remainingToPay, currency: currency)
                    }
                }
                if status.owed > 0, status.owed != status.remainingToPay {
                    PillButton(title: "Everything · \(money(status.owed, currency))", tint: Theme.textPrimary) {
                        amountText = Amounts.text(minor: status.owed, currency: currency)
                    }
                }
            }
        }
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            day = today.key
            let suggested = status.remainingToPay > 0 ? status.remainingToPay : max(status.owed, 0)
            amountText = Amounts.text(minor: suggested, currency: currency)
        }
    }
}

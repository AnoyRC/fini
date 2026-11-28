import FiniCore
import SwiftData
import SwiftUI

/// The people the user splits costs with, and who owes whom.
struct PeopleView: View {
    @Environment(Today.self) private var today
    @Environment(\.currencyCode) private var currency

    @Query(filter: Persona.live, sort: \Persona.createdAt) private var personas: [Persona]
    @Query(filter: LedgerEntry.live) private var entries: [LedgerEntry]

    @State private var showsNewPerson = false

    var body: some View {
        let balances = Calc.personaBalances(entries: entries, today: today.key)
        let owedToMe = personas.reduce(0) { $0 + max(balances[$1.id] ?? 0, 0) }
        let iOwe = personas.reduce(0) { $0 + max(-(balances[$1.id] ?? 0), 0) }

        ScreenScroll {
            if personas.isEmpty {
                EmptyState(
                    symbol: "person.2",
                    title: "No one here yet",
                    message: "Add the people you share costs with. When you split an expense, fini keeps track of who owes what.",
                    actionTitle: "Add a person",
                    action: { showsNewPerson = true }
                )
            } else {
                HStack(spacing: Theme.Space.s) {
                    StatTile(title: "You're owed", value: money(owedToMe, currency), tint: owedToMe > 0 ? Theme.positive : Theme.textPrimary)
                    StatTile(title: "You owe", value: money(iOwe, currency), tint: iOwe > 0 ? Theme.accent : Theme.textPrimary)
                }

                Panel {
                    ForEach(personas) { persona in
                        NavigationLink(value: persona) {
                            PersonaRow(persona: persona, balance: balances[persona.id] ?? 0)
                        }
                        .buttonStyle(.plain)
                        if persona.id != personas.last?.id { RowDivider() }
                    }
                }
            }
        }
        .navigationTitle("People")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add a person", systemImage: "plus") { showsNewPerson = true }
            }
        }
        .navigationDestination(for: Persona.self) { persona in
            PersonaDetailView(persona: persona)
        }
        .sheet(isPresented: $showsNewPerson) {
            PersonaFormSheet(persona: nil)
        }
    }
}

struct PersonaRow: View {
    let persona: Persona
    /// Positive = they owe the user.
    let balance: Int
    var showsChevron: Bool = true

    @Environment(\.currencyCode) private var currency

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            IconBadge(text: persona.badgeText, color: persona.color, size: 40)
            Text(persona.name)
                .font(.body.weight(.medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            Spacer(minLength: Theme.Space.s)
            VStack(alignment: .trailing, spacing: 1) {
                Text(balance == 0 ? "Settled" : money(abs(balance), currency))
                    .font(.body.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(balance > 0 ? Theme.positive : (balance < 0 ? Theme.accent : Theme.textTertiary))
                if balance != 0 {
                    Text(balance > 0 ? "owes you" : "you owe")
                        .font(.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            if showsChevron { Chevron() }
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}

/// One person: the balance, settle up, and everything shared with them.
struct PersonaDetailView: View {
    let persona: Persona

    @Environment(FiniStore.self) private var store
    @Environment(Today.self) private var today
    @Environment(\.currencyCode) private var currency
    @Environment(\.dismiss) private var dismiss

    @Query(filter: LedgerEntry.live, sort: \LedgerEntry.dayKey, order: .reverse) private var entries: [LedgerEntry]

    @State private var showsSettle = false
    @State private var showsEdit = false
    @State private var editor: EditorRequest?

    var body: some View {
        let shared = entries.filter { $0.snapshot.involvedPersonaIDs.contains(persona.id) }
        let balance = shared.reduce(0) { $0 + $1.snapshot.personaDelta(for: persona.id) }

        ScreenScroll {
            BigStat(
                label: balance > 0 ? "\(persona.name) owes you" : (balance < 0 ? "You owe \(persona.name)" : "All settled"),
                minor: abs(balance),
                color: balance > 0 ? Theme.positive : (balance < 0 ? Theme.accent : Theme.textPrimary)
            )

            PrimaryButton(title: "Settle up", isEnabled: true) { showsSettle = true }

            SectionLabel(text: "Shared with \(persona.name)").padding(.top, Theme.Space.s)
            if shared.isEmpty {
                Text("Nothing yet. Split an expense with \(persona.name) from the + button.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.textTertiary)
            } else {
                Panel {
                    ForEach(shared) { entry in
                        SharedEntryRow(entry: entry, persona: persona)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if entry.kind == .expense { editor = EditorRequest(mode: .edit(entry)) }
                            }
                            .contextMenu {
                                Button("Delete", systemImage: "trash", role: .destructive) {
                                    store.deleteEntry(entry)
                                }
                            }
                        if entry.id != shared.last?.id { RowDivider() }
                    }
                }
            }
        }
        .navigationTitle(persona.name)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Edit", systemImage: "pencil") { showsEdit = true }
            }
        }
        .sheet(isPresented: $showsSettle) {
            SettleSheet(persona: persona, balance: balance, trip: nil)
        }
        .sheet(isPresented: $showsEdit) {
            PersonaFormSheet(persona: persona) { dismiss() }
        }
        .sheet(item: $editor) { request in
            EntryEditorView(mode: request.mode)
        }
    }
}

/// An entry as seen from one person's side: what it changed between you.
struct SharedEntryRow: View {
    let entry: LedgerEntry
    let persona: Persona

    @Environment(\.currencyCode) private var currency

    var body: some View {
        let delta = entry.snapshot.personaDelta(for: persona.id)
        HStack(spacing: Theme.Space.m) {
            IconBadge(
                symbol: entry.kind == .settlement ? "arrow.left.arrow.right" : (entry.category?.symbol ?? "circle.dashed"),
                color: entry.kind == .settlement ? settlementColor : (entry.category?.color ?? Theme.textSecondary),
                size: 40
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: Theme.Space.s)
            VStack(alignment: .trailing, spacing: 1) {
                Text(money(abs(delta), currency))
                    .font(.body.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(amountColor(delta))
                Text(caption(delta))
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    /// Money coming in reads as good news; money going out is neutral.
    private var settlementColor: Color {
        entry.direction == .inflow ? Theme.positive : Theme.textSecondary
    }

    private func amountColor(_ delta: Int) -> Color {
        if entry.kind == .settlement {
            return entry.direction == .inflow ? Theme.positive : Theme.textPrimary
        }
        return delta > 0 ? Theme.positive : (delta < 0 ? Theme.accent : Theme.textTertiary)
    }

    private var title: String {
        if !entry.title.isEmpty { return entry.title }
        return entry.kind == .settlement ? "Settlement" : (entry.category?.name ?? "Expense")
    }

    private var detail: String {
        var parts = [entry.day.shortDate]
        if entry.kind == .expense {
            let payer = entry.paidBy?.name ?? "You"
            parts.append("\(payer) paid \(money(entry.amountMinor, currency))")
        }
        if let trip = entry.trip { parts.append(trip.name) }
        return parts.joined(separator: " · ")
    }

    private func caption(_ delta: Int) -> String {
        if entry.kind == .settlement {
            return entry.direction == .inflow ? "paid you" : "you paid"
        }
        if delta > 0 { return "their share" }
        if delta < 0 { return "your share" }
        return "not between you"
    }
}

/// Adds or edits a person.
struct PersonaFormSheet: View {
    let persona: Persona?
    var onDelete: () -> Void = {}

    @Environment(FiniStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var emoji = ""
    @State private var colorHex = Palette.next(0)
    @State private var confirmsDelete = false
    @State private var didLoad = false

    var body: some View {
        SheetScaffold(
            title: persona == nil ? "New person" : "Edit person",
            saveTitle: persona == nil ? "Add" : "Save",
            canSave: !name.trimmingCharacters(in: .whitespaces).isEmpty,
            onSave: save
        ) {
            HStack {
                Spacer()
                IconBadge(
                    text: emoji.isEmpty ? (name.first.map { String($0).uppercased() } ?? "?") : emoji,
                    color: Color(hex: colorHex),
                    size: 72
                )
                Spacer()
            }
            .padding(.vertical, Theme.Space.s)

            FieldGroup {
                TextFieldRow(title: "Name", placeholder: "Anu", text: $name)
                RowDivider()
                TextFieldRow(title: "Emoji", placeholder: "Optional", text: $emoji)
            }

            FieldGroup {
                FieldRow(title: "Colour") {
                    HStack(spacing: 8) {
                        ForEach(Palette.all, id: \.self) { hex in
                            Button {
                                colorHex = hex
                            } label: {
                                Circle()
                                    .fill(Color(hex: hex))
                                    .frame(width: 22, height: 22)
                                    .overlay {
                                        if hex == colorHex {
                                            Circle().stroke(Theme.textPrimary, lineWidth: 2).padding(-3)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Colour \(hex)")
                            .accessibilityAddTraits(hex == colorHex ? .isSelected : [])
                        }
                    }
                }
            }

            if persona != nil {
                DestructiveButton(title: "Delete person") { confirmsDelete = true }
            }
        }
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            if let persona {
                name = persona.name
                emoji = persona.emoji
                colorHex = persona.colorHex
            } else {
                colorHex = Palette.next(store.livePersonas().count)
            }
        }
        .onChange(of: emoji) { _, newValue in
            // Keep a single emoji (one character).
            if newValue.count > 1 { emoji = String(newValue.suffix(1)) }
        }
        .confirmationDialog("Delete this person?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete person", role: .destructive) {
                if let persona { store.deletePersona(persona) }
                dismiss()
                onDelete()
            }
        } message: {
            Text("Anything still owed between you stops being counted. Past expenses stay in your history.")
        }
    }

    private func save() {
        if let persona {
            store.updatePersona(persona) {
                $0.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                $0.emoji = emoji
                $0.colorHex = colorHex
            }
        } else {
            store.addPersona(name: name, emoji: emoji, colorHex: colorHex)
        }
    }
}

/// Records money changing hands with a person.
struct SettleSheet: View {
    let persona: Persona
    /// Positive = they owe the user. Used for the suggested amount and direction.
    let balance: Int
    let trip: Trip?

    @Environment(FiniStore.self) private var store
    @Environment(Today.self) private var today
    @Environment(\.currencyCode) private var currency

    @State private var direction: FlowDirection = .inflow
    @State private var amountText = ""
    @State private var day = DayKey(date: .now)
    @State private var didLoad = false

    private var amountMinor: Int { Amounts.parse(amountText, currency: currency) }

    var body: some View {
        SheetScaffold(
            title: "Settle up",
            saveTitle: "Record",
            canSave: amountMinor > 0,
            onSave: {
                store.settle(with: persona, amountMinor: amountMinor, direction: direction, day: day, trip: trip)
            }
        ) {
            HStack {
                Spacer()
                SegmentedPill(
                    options: [(FlowDirection.inflow, "\(persona.name) paid me"), (FlowDirection.outflow, "I paid \(persona.name)")],
                    selection: $direction
                )
                Spacer()
            }

            FieldGroup(footer: footer) {
                AmountFieldRow(title: "Amount", text: $amountText)
                RowDivider()
                DayFieldRow(title: "On", day: $day)
            }
        }
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            day = today.key
            direction = balance >= 0 ? .inflow : .outflow
            amountText = Amounts.text(minor: abs(balance), currency: currency)
        }
    }

    private var footer: String {
        direction == .inflow
            ? "The amount is added to your bank balance and taken off what \(persona.name) owes you."
            : "The amount comes out of your bank balance and off what you owe \(persona.name)."
    }
}

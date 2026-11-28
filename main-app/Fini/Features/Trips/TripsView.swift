import FiniCore
import SwiftData
import SwiftUI

/// Trips and events: a period whose spending is tracked on its own.
struct TripsView: View {
    @Environment(Today.self) private var today
    @Environment(\.currencyCode) private var currency

    @Query(filter: Trip.live, sort: \Trip.startDayKey, order: .reverse) private var trips: [Trip]
    @Query(filter: LedgerEntry.live) private var entries: [LedgerEntry]

    @State private var showsNewTrip = false

    var body: some View {
        let active = trips.filter { $0.covers(today.key) }
        let upcoming = trips.filter { $0.startDayKey > today.key.value }
        let past = trips.filter { ($0.endDayKey ?? Int.max) < today.key.value }

        ScreenScroll {
            if trips.isEmpty {
                EmptyState(
                    symbol: "airplane",
                    title: "No trips yet",
                    message: "Start a trip or event to see what it cost, what your share was, and who owes whom at the end.",
                    actionTitle: "Start a trip",
                    action: { showsNewTrip = true }
                )
            } else {
                group("Happening now", active)
                group("Coming up", upcoming)
                group("Past", past)
            }
        }
        .navigationTitle("Trips")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Start a trip", systemImage: "plus") { showsNewTrip = true }
            }
        }
        .navigationDestination(for: Trip.self) { trip in
            TripDetailView(trip: trip)
        }
        .sheet(isPresented: $showsNewTrip) {
            TripFormSheet(trip: nil)
        }
    }

    @ViewBuilder
    private func group(_ title: String, _ list: [Trip]) -> some View {
        if !list.isEmpty {
            SectionLabel(text: title).padding(.top, Theme.Space.s)
            ForEach(list) { trip in
                NavigationLink(value: trip) {
                    TripTile(trip: trip, summary: Calc.tripSummary(trip, entries: entries), today: today.key)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct TripTile: View {
    let trip: Trip
    let summary: TripSummary
    let today: DayKey

    @Environment(\.currencyCode) private var currency

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(spacing: Theme.Space.m) {
                IconBadge(symbol: "airplane", text: trip.emoji, color: Color(hex: "3E9BFF"), size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(trip.name)
                        .font(.headline)
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: Theme.Space.s)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(money(summary.total, currency))
                        .font(.body.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.textPrimary)
                    Text("yours \(money(summary.myShare, currency))")
                        .font(.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
                Chevron()
            }
            if let budget = trip.budgetMinor, budget > 0 {
                MeterBar(
                    fraction: Double(summary.total) / Double(budget),
                    tint: summary.total > budget ? Theme.accent : Color(hex: "3E9BFF")
                )
            }
        }
        .padding(Theme.Space.l)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
    }

    private var subtitle: String {
        var parts = [trip.dateRangeLabel(today: today)]
        let count = trip.liveMembers.count
        if count > 0 { parts.append(count == 1 ? "with 1 person" : "with \(count) people") }
        return parts.joined(separator: " · ")
    }
}

/// One trip: cost, the user's share, the budget, who owes whom, and its entries.
struct TripDetailView: View {
    let trip: Trip

    @Environment(FiniStore.self) private var store
    @Environment(Today.self) private var today
    @Environment(\.currencyCode) private var currency
    @Environment(\.dismiss) private var dismiss

    @Query(filter: LedgerEntry.live, sort: \LedgerEntry.dayKey, order: .reverse) private var entries: [LedgerEntry]
    @Query(filter: SpendCategory.live, sort: \SpendCategory.sortOrder) private var categories: [SpendCategory]

    @State private var showsEdit = false
    @State private var editor: EditorRequest?
    @State private var settling: Persona?
    @State private var confirming: LedgerEntry?
    @State private var showsBuyForex = false
    @State private var showsConvertForex = false

    /// The trip's own currency, when it has one.
    private var foreignCode: String? {
        guard let code = trip.currencyCode, code != currency else { return nil }
        return code
    }

    var body: some View {
        let tripEntries = entries.filter { $0.trip?.id == trip.id }
        let summary = TripSummarizer.summary(entries: tripEntries.map(\.snapshot))
        let forex = Forex.status(entries: tripEntries.map(\.snapshot))
        let isOver = (trip.endDayKey ?? Int.max) < today.key.value
        let isRunning = trip.covers(today.key)

        ScreenScroll {
            BigStat(
                label: trip.emoji.isEmpty ? "Trip cost" : "\(trip.emoji) Trip cost",
                minor: summary.total,
                caption: trip.dateRangeLabel(today: today.key)
            )

            HStack(spacing: Theme.Space.s) {
                StatTile(title: "Your share", value: money(summary.myShare, currency))
                StatTile(title: "You paid", value: money(summary.paidByMe, currency))
                if let budget = trip.budgetMinor, budget > 0 {
                    let left = budget - summary.total
                    StatTile(
                        title: left >= 0 ? "Budget left" : "Over budget",
                        value: money(abs(left), currency),
                        tint: left >= 0 ? Theme.textPrimary : Theme.accent
                    )
                }
            }

            if let budget = trip.budgetMinor, budget > 0 {
                MeterBar(
                    fraction: Double(summary.total) / Double(budget),
                    tint: summary.total > budget ? Theme.accent : Color(hex: "3E9BFF")
                )
            }

            if let code = foreignCode {
                ForexPanel(
                    status: forex, foreignCode: code,
                    onBuy: { showsBuyForex = true },
                    onConvert: { showsConvertForex = true }
                )
            }

            if !isOver {
                PrimaryButton(title: "Add a trip expense") {
                    let day = isRunning ? today.key : DayKey(trip.startDayKey)
                    editor = EditorRequest(mode: .new(kind: .expense, day: day, trip: trip))
                }
            }

            membersSection(summary)
            categorySection(summary)
            entriesSection(tripEntries)

            if isRunning, trip.endDayKey == nil || (trip.endDayKey ?? 0) > today.key.value {
                DestructiveButton(title: "End trip today") {
                    store.endTrip(trip, on: today.key)
                }
                .padding(.top, Theme.Space.s)
            }
        }
        .navigationTitle(trip.name)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Edit", systemImage: "pencil") { showsEdit = true }
            }
        }
        .sheet(isPresented: $showsEdit) {
            TripFormSheet(trip: trip) { dismiss() }
        }
        .sheet(item: $editor) { request in
            EntryEditorView(mode: request.mode)
        }
        .sheet(item: $settling) { persona in
            SettleSheet(persona: persona, balance: summary.balances[persona.id] ?? 0, trip: trip)
        }
        .sheet(item: $confirming) { entry in
            ConfirmAmountSheet(entry: entry)
        }
        .sheet(isPresented: $showsBuyForex) {
            if let code = foreignCode {
                BuyForexSheet(trip: trip, foreignCode: code)
            }
        }
        .sheet(isPresented: $showsConvertForex) {
            if let code = foreignCode {
                ConvertForexSheet(trip: trip, status: forex, foreignCode: code)
            }
        }
    }

    @ViewBuilder
    private func membersSection(_ summary: TripSummary) -> some View {
        let members = trip.liveMembers
        if !members.isEmpty {
            SectionLabel(text: "Who owes whom").padding(.top, Theme.Space.s)
            Panel {
                ForEach(members) { persona in
                    let balance = summary.balances[persona.id] ?? 0
                    HStack(spacing: Theme.Space.s) {
                        PersonaRow(persona: persona, balance: balance, showsChevron: false)
                        if balance != 0 {
                            PillButton(title: "Settle", tint: Theme.textPrimary) { settling = persona }
                        }
                    }
                    if persona.id != members.last?.id { RowDivider() }
                }
            }
            Text("Balances here count this trip only. Each person's page shows everything between you.")
                .font(.footnote)
                .foregroundStyle(Theme.textTertiary)
        }
    }

    @ViewBuilder
    private func categorySection(_ summary: TripSummary) -> some View {
        let byID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
        let rows = summary.byCategory
            .filter { $0.value > 0 }
            .sorted { $0.value > $1.value }
        if rows.count > 1 {
            SectionLabel(text: "By category").padding(.top, Theme.Space.s)
            Panel {
                ForEach(rows, id: \.key) { id, amount in
                    let category = id.flatMap { byID[$0] }
                    HStack(spacing: Theme.Space.m) {
                        IconBadge(
                            symbol: category?.symbol ?? "circle.dashed",
                            color: category?.color ?? Theme.textSecondary,
                            size: 36
                        )
                        Text(category?.name ?? "No category")
                            .font(.body.weight(.medium))
                            .foregroundStyle(Theme.textPrimary)
                        Spacer()
                        Text(money(amount, currency))
                            .font(.body.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.textPrimary)
                    }
                    .padding(.vertical, 10)
                    if id != rows.last?.key { RowDivider() }
                }
            }
        }
    }

    @ViewBuilder
    private func entriesSection(_ tripEntries: [LedgerEntry]) -> some View {
        SectionLabel(text: "Entries").padding(.top, Theme.Space.s)
        if tripEntries.isEmpty {
            Text("Nothing logged for this trip yet.")
                .font(.subheadline)
                .foregroundStyle(Theme.textTertiary)
        } else {
            Panel {
                ForEach(tripEntries) { entry in
                    EntryRow(entry: entry, showsDay: true)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard entry.kind == .expense else { return }
                            if entry.isEstimate {
                                confirming = entry
                            } else {
                                editor = EditorRequest(mode: .edit(entry))
                            }
                        }
                        .contextMenu {
                            if entry.kind == .expense {
                                Button("Edit", systemImage: "pencil") { editor = EditorRequest(mode: .edit(entry)) }
                            }
                            Button("Delete", systemImage: "trash", role: .destructive) {
                                store.deleteEntry(entry)
                            }
                        }
                    if entry.id != tripEntries.last?.id { RowDivider() }
                }
            }
        }
    }
}

/// Starts or edits a trip.
struct TripFormSheet: View {
    let trip: Trip?
    var onDelete: () -> Void = {}

    @Environment(FiniStore.self) private var store
    @Environment(Today.self) private var today
    @Environment(\.currencyCode) private var currency
    @Environment(\.dismiss) private var dismiss

    @Query(filter: Persona.live, sort: \Persona.createdAt) private var personas: [Persona]
    @Query(filter: LedgerEntry.live) private var entries: [LedgerEntry]

    @State private var name = ""
    @State private var emoji = ""
    /// Empty means the home currency.
    @State private var currencyCode = ""
    @State private var start = DayKey(date: .now)
    @State private var hasEnd = false
    @State private var end = DayKey(date: .now)
    @State private var budgetText = ""
    @State private var memberIDs: Set<UUID> = []
    @State private var newName = ""
    @State private var confirmsDelete = false
    @State private var didLoad = false

    var body: some View {
        SheetScaffold(
            title: trip == nil ? "Start a trip" : "Edit trip",
            saveTitle: trip == nil ? "Start" : "Save",
            canSave: !name.trimmingCharacters(in: .whitespaces).isEmpty,
            onSave: save
        ) {
            FieldGroup {
                TextFieldRow(title: "Name", placeholder: "Goa weekend", text: $name)
                RowDivider()
                TextFieldRow(title: "Emoji", placeholder: "Optional", text: $emoji)
            }

            FieldGroup(footer: currencyNote) {
                FieldRow(title: "Spending currency") {
                    Picker("Spending currency", selection: $currencyCode) {
                        Text("\(currency) · home").tag("")
                        Section {
                            ForEach(CurrencyList.popular(excluding: currency), id: \.self) { code in
                                Text(CurrencyList.label(code)).tag(code)
                            }
                        }
                        Section {
                            ForEach(CurrencyList.others(excluding: currency), id: \.self) { code in
                                Text(CurrencyList.label(code)).tag(code)
                            }
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .tint(Theme.textPrimary)
                    .disabled(currencyIsLocked)
                }
            }

            FieldGroup(footer: "While the trip is on, new expenses are filed under it and split with its people by default. You can change either on any expense.") {
                DayFieldRow(title: "Starts", day: $start)
                RowDivider()
                ToggleRow(title: "Has an end date", isOn: $hasEnd)
                if hasEnd {
                    RowDivider()
                    DayFieldRow(title: "Ends", day: $end)
                }
                RowDivider()
                AmountFieldRow(title: "Budget", text: $budgetText)
            }

            SectionLabel(text: "Who's coming")
            FieldGroup {
                ForEach(personas) { persona in
                    let isIn = memberIDs.contains(persona.id)
                    Button {
                        if isIn { memberIDs.remove(persona.id) } else { memberIDs.insert(persona.id) }
                    } label: {
                        HStack(spacing: Theme.Space.m) {
                            IconBadge(text: persona.badgeText, color: persona.color, size: 36)
                            Text(persona.name)
                                .font(.body.weight(.medium))
                                .foregroundStyle(Theme.textPrimary)
                            Spacer()
                            Image(systemName: isIn ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isIn ? Theme.positive : Theme.textTertiary)
                        }
                        .frame(minHeight: 52)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isIn ? .isSelected : [])
                    RowDivider()
                }
                HStack(spacing: Theme.Space.m) {
                    Image(systemName: "plus")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 36, height: 36)
                        .background(Theme.chip, in: Circle())
                    TextField("Add a person", text: $newName)
                        .textFieldStyle(.plain)
                        .submitLabel(.done)
                        .onSubmit(addPerson)
                    if !newName.trimmingCharacters(in: .whitespaces).isEmpty {
                        PillButton(title: "Add", tint: Theme.textPrimary, action: addPerson)
                    }
                }
                .frame(minHeight: 52)
            }

            if let trip {
                let held = Calc.forexStatus(trip, entries: entries).balanceForeign
                if held != 0, let code = trip.currencyCode {
                    Text("This trip still holds \(Money.format(minor: held, currencyCode: code)) of forex. Convert it back from the trip's page before deleting the trip, so that money isn't lost track of.")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, Theme.Space.s)
                } else {
                    DestructiveButton(title: "Delete trip") { confirmsDelete = true }
                }
            }
        }
        .onAppear(perform: load)
        .onChange(of: emoji) { _, newValue in
            if newValue.count > 1 { emoji = String(newValue.suffix(1)) }
        }
        .confirmationDialog("Delete this trip?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete trip", role: .destructive) {
                if let trip { store.deleteTrip(trip) }
                dismiss()
                onDelete()
            }
        } message: {
            Text("Its expenses stay in your history and still count; they just stop being grouped as a trip.")
        }
    }

    /// A trip's currency can't change once entries have been made in it.
    private var currencyIsLocked: Bool {
        guard let trip else { return false }
        return entries.contains {
            $0.trip?.id == trip.id && ($0.foreignAmountMinor != nil || $0.kind == .forex)
        }
    }

    private var currencyNote: String {
        if currencyIsLocked {
            return "The currency is fixed because this trip already has entries in it."
        }
        if currencyCode.isEmpty {
            return "Going abroad? Pick the currency you'll spend in, and you can track forex on the trip."
        }
        return "Trip expenses are typed in \(currencyCode). After starting, buy forex from the trip's page; it's kept apart from what's left this month."
    }

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        if let trip {
            name = trip.name
            emoji = trip.emoji
            currencyCode = trip.currencyCode ?? ""
            start = DayKey(trip.startDayKey)
            hasEnd = trip.endDayKey != nil
            end = trip.endDayKey.map { DayKey($0) } ?? start.adding(days: 3)
            budgetText = trip.budgetMinor.map { Amounts.text(minor: $0, currency: currency) } ?? ""
            memberIDs = Set(trip.liveMembers.map(\.id))
        } else {
            start = today.key
            end = today.key.adding(days: 3)
        }
    }

    private func addPerson() {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let persona = store.addPersona(name: trimmed)
        memberIDs.insert(persona.id)
        newName = ""
    }

    private func save() {
        let budget = Amounts.parse(budgetText, currency: currency)
        let members = personas.filter { memberIDs.contains($0.id) }
        let endDay = hasEnd ? max(end, start) : nil
        if let trip {
            store.updateTrip(trip) {
                $0.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                $0.emoji = emoji
                $0.startDayKey = start.value
                $0.endDayKey = endDay?.value
                $0.budgetMinor = budget > 0 ? budget : nil
                $0.members = members
                if !currencyIsLocked {
                    $0.currencyCode = currencyCode.isEmpty ? nil : currencyCode
                }
            }
        } else {
            store.addTrip(
                name: name, emoji: emoji, start: start, end: endDay,
                budgetMinor: budget > 0 ? budget : nil, members: members,
                currencyCode: currencyCode.isEmpty ? nil : currencyCode
            )
        }
    }
}

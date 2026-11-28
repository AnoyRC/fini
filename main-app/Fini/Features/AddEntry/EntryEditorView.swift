import FiniCore
import SwiftData
import SwiftUI

/// How a new entry repeats.
enum RepeatChoice: String, CaseIterable, Identifiable {
    case once, daily, weekly, monthly, yearly

    var id: String { rawValue }

    var frequency: Frequency? {
        switch self {
        case .once: nil
        case .daily: .daily
        case .weekly: .weekly
        case .monthly: .monthly
        case .yearly: .yearly
        }
    }

    func title(startingOn day: DayKey) -> String {
        guard let frequency else { return "One time" }
        return Recurrence(frequency: frequency, start: day).summary
    }

    var chipTitle: String {
        frequency?.label ?? "One time"
    }
}

enum SplitMode: Hashable {
    case equal, custom
}

/// The pickers that open as floating cards from the chip row.
enum EditorPicker: String, Identifiable {
    case date, category, paidWith, split, trip, repeats
    var id: String { rawValue }
}

/// The add / edit sheet for an expense or income: a big amount, a title, and
/// a row of chips for everything else.
struct EntryEditorView: View {
    let mode: EntryEditorMode

    @Environment(\.dismiss) private var dismiss
    @Environment(FiniStore.self) private var store
    @Environment(Today.self) private var today
    @Environment(\.currencyCode) private var currency

    @Query(filter: SpendCategory.live, sort: \SpendCategory.sortOrder) private var categories: [SpendCategory]
    @Query(filter: CreditCard.live, sort: \CreditCard.createdAt) private var cards: [CreditCard]
    @Query(filter: Persona.live, sort: \Persona.createdAt) private var personas: [Persona]
    @Query(filter: Trip.live, sort: \Trip.startDayKey, order: .reverse) private var trips: [Trip]

    @State private var kind: EntryKind = .expense
    @State private var amount = AmountInput(fractionDigits: 2)
    @State private var title = ""
    @State private var day = DayKey(date: .now)
    @State private var category: SpendCategory?
    @State private var card: CreditCard?
    @State private var paidBy: Persona?
    @State private var trip: Trip?
    @State private var repeatChoice: RepeatChoice = .once

    // Split
    @State private var includesMe = true
    @State private var participants: [Persona] = []
    @State private var splitMode: SplitMode = .equal
    /// Custom amounts as typed, keyed by persona id (`nil` = the user).
    @State private var customAmounts: [UUID?: String] = [:]
    /// Once the user edits the split or trip, defaults stop overriding it.
    @State private var splitTouched = false
    @State private var tripTouched = false

    @State private var picker: EditorPicker?
    @State private var didLoad = false
    @FocusState private var focus: Field?

    private enum Field { case amount, title }

    private var isEditing: Bool {
        if case .edit = mode { return true }
        return false
    }

    private var isRepeating: Bool { repeatChoice != .once }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            VStack(alignment: .leading, spacing: Theme.Space.s) {
                AmountInputText(input: amount, size: 54)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { focus = .amount }

                TextField(kind == .income ? "Where from?" : "What was it for?", text: $title)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(Theme.textPrimary)
                    .textFieldStyle(.plain)
                    .focused($focus, equals: .title)
                    .submitLabel(.done)
                    .onSubmit { focus = .amount }
            }
            .padding(.horizontal, Theme.Space.xl)
            .padding(.top, Theme.Space.l)

            Spacer(minLength: Theme.Space.m)

            if let problem = splitProblem {
                Text(problem)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.Space.xl)
                    .padding(.bottom, Theme.Space.s)
            }

            chipRow

            if amount.minor > 0 {
                PrimaryButton(title: saveTitle, isEnabled: canSave, action: save)
                    .padding(.horizontal, Theme.Space.xl)
                    .padding(.top, Theme.Space.m)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            if focus != .title {
                Keypad(input: $amount)
                    .padding(.horizontal, Theme.Space.l)
                    .padding(.top, Theme.Space.m)
                    .transition(.opacity)
            }
        }
        .padding(.bottom, Theme.Space.m)
        .animation(.snappy(duration: 0.25), value: amount.minor > 0)
        .animation(.snappy(duration: 0.25), value: focus)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.surface.ignoresSafeArea())
        // Typing on a hardware keyboard fills the amount.
        .focusable()
        .focusEffectDisabled()
        .focused($focus, equals: .amount)
        .onKeyPress(phases: .down) { press in
            guard focus != .title, picker == nil else { return .ignored }
            if press.key == .delete {
                amount.deleteLast()
                return .handled
            }
            if press.key == .return {
                if canSave { save() }
                return .handled
            }
            if let character = press.characters.first, amount.handle(character: character) {
                return .handled
            }
            return .ignored
        }
        .floatingCard(item: $picker) { picker in
            pickerCard(picker)
        }
        .onAppear(perform: load)
        .onChange(of: picker) { _, newValue in
            // Whenever a picker closes, typing goes back to the amount.
            if newValue == nil { focus = .amount }
        }
        .onChange(of: day) { _, _ in applyTripDefault() }
        .onChange(of: kind) { _, _ in
            if category?.kind != kind { category = nil }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        .presentationBackground(Theme.surface)
        .presentationCornerRadius(Theme.Radius.floatingCard)
        #if os(macOS)
        .frame(width: 440, height: 700)
        #endif
    }

    // MARK: Top bar

    private var topBar: some View {
        ZStack {
            SegmentedPill(
                options: [(EntryKind.expense, "Expense"), (EntryKind.income, "Income")],
                selection: $kind
            )
            HStack {
                if case .edit(let entry) = mode {
                    Button {
                        store.deleteEntry(entry)
                        NotificationScheduler.shared.refresh(store: store, today: today.key)
                        dismiss()
                    } label: {
                        Image(systemName: "trash")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(Theme.accent)
                            .frame(width: 32, height: 32)
                            .background(Theme.chip, in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Delete entry")
                }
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
    }

    // MARK: Chips

    private var chipRow: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Theme.Space.s) {
                Chip(
                    symbol: "calendar",
                    title: day.relativeLabel(today: today.key),
                    isActive: day != today.key
                ) { open(.date) }

                Chip(
                    symbol: category?.symbol ?? "tag",
                    title: category?.name ?? "Category",
                    isActive: category != nil
                ) { open(.category) }

                if kind == .expense {
                    Chip(
                        symbol: paidBy != nil ? "person.fill" : (card != nil ? "creditcard.fill" : "building.columns.fill"),
                        title: paidWithTitle,
                        isActive: paidBy != nil || card != nil
                    ) { open(.paidWith) }

                    if !isRepeating {
                        Chip(
                            symbol: "person.2.fill",
                            title: splitTitle,
                            isActive: !participants.isEmpty
                        ) { open(.split) }

                        if !trips.isEmpty {
                            Chip(
                                symbol: "airplane",
                                title: trip.map { $0.emoji.isEmpty ? $0.name : "\($0.emoji) \($0.name)" } ?? "No trip",
                                isActive: trip != nil
                            ) { open(.trip) }
                        }
                    }
                }

                if !isEditing, !hasSplitOrTrip {
                    Chip(
                        symbol: "repeat",
                        title: repeatChoice.chipTitle,
                        isActive: isRepeating
                    ) { open(.repeats) }
                }
            }
            .padding(.horizontal, Theme.Space.xl)
        }
        .scrollIndicators(.never)
    }

    private var hasSplitOrTrip: Bool {
        kind == .expense && (!participants.isEmpty || paidBy != nil || trip != nil)
    }

    private var paidWithTitle: String {
        if let paidBy { return "\(paidBy.name) paid" }
        return card?.name ?? "Bank"
    }

    private var splitTitle: String {
        guard !participants.isEmpty else { return "Just me" }
        let count = participants.count + (includesMe ? 1 : 0)
        return "Split · \(count)"
    }

    private func open(_ picker: EditorPicker) {
        focus = .amount
        self.picker = picker
    }

    // MARK: Pickers

    @ViewBuilder
    private func pickerCard(_ picker: EditorPicker) -> some View {
        switch picker {
        case .date:
            CalendarCard(selection: $day, today: today.key) { self.picker = nil }

        case .category:
            CategoryPickerCard(
                categories: categories.filter { $0.kind == kind && !$0.isArchived },
                selection: $category
            ) { self.picker = nil }

        case .paidWith:
            PaidWithPickerCard(
                cards: cards.filter { !$0.isArchived },
                personas: personas,
                card: $card,
                paidBy: $paidBy,
                allowsPersonaPayer: !isRepeating
            ) { self.picker = nil }

        case .split:
            SplitEditorCard(
                total: amount.minor,
                personas: personas,
                payer: paidBy,
                includesMe: $includesMe,
                participants: $participants,
                mode: $splitMode,
                customAmounts: $customAmounts,
                onChange: { splitTouched = true },
                onDone: { self.picker = nil }
            )

        case .trip:
            TripPickerCard(trips: trips, today: today.key, selection: $trip) { picked in
                tripTouched = true
                if !splitTouched {
                    participants = picked?.liveMembers ?? []
                }
                self.picker = nil
            }

        case .repeats:
            VStack(spacing: 0) {
                FloatingCardTitle(title: "Repeat")
                VStack(spacing: 2) {
                    ForEach(RepeatChoice.allCases) { choice in
                        RadioRow(title: choice.title(startingOn: day), isSelected: repeatChoice == choice) {
                            repeatChoice = choice
                            self.picker = nil
                        }
                    }
                }
                .padding(.horizontal, Theme.Space.s)
                .padding(.bottom, Theme.Space.l)
            }
        }
    }

    // MARK: Split maths

    /// Everyone in the split, the user first. Empty when it isn't split.
    private var splitPeople: [Persona?] {
        guard kind == .expense, !isRepeating, !participants.isEmpty else { return [] }
        return (includesMe ? [nil] : []) + participants.map { Optional($0) }
    }

    private var shareDrafts: [ShareDraft] {
        let people = splitPeople
        guard !people.isEmpty else { return [] }
        switch splitMode {
        case .equal:
            let shares = SplitCalculator.equal(
                total: amount.minor, participants: people.map { $0?.id }, payer: paidBy?.id
            )
            return zip(people, shares).map { ShareDraft(persona: $0, amountMinor: $1.amount) }
        case .custom:
            return people.map { person in
                ShareDraft(
                    persona: person,
                    amountMinor: SplitEditorCard.parse(customAmounts[person?.id] ?? "", currency: currency)
                )
            }
        }
    }

    /// A message when custom shares don't add up; `nil` when the split is fine.
    private var splitProblem: String? {
        guard !splitPeople.isEmpty, splitMode == .custom, amount.minor > 0 else { return nil }
        let remainder = SplitCalculator.unassigned(
            total: amount.minor,
            shares: shareDrafts.map { Share(personaID: $0.persona?.id, amount: $0.amountMinor) }
        )
        if remainder > 0 { return "\(money(remainder, currency)) of the split is still unassigned." }
        if remainder < 0 { return "The split adds up to \(money(-remainder, currency)) too much." }
        return nil
    }

    // MARK: Load and save

    private var saveTitle: String {
        if isEditing { return "Save" }
        return isRepeating ? "Add and repeat" : "Add"
    }

    private var canSave: Bool {
        amount.minor > 0 && splitProblem == nil
    }

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        let digits = Money.fractionDigits(for: currency)

        switch mode {
        case .new(let newKind, let newDay, let newTrip):
            kind = newKind
            day = newDay
            amount = AmountInput(fractionDigits: digits)
            if let newTrip {
                trip = newTrip
                tripTouched = true
                participants = newTrip.liveMembers
            } else {
                applyTripDefault()
            }

        case .edit(let entry):
            kind = entry.kind
            day = entry.day
            amount = AmountInput(minor: entry.amountMinor, currencyCode: currency)
            title = entry.title
            category = entry.category
            card = entry.card
            paidBy = entry.paidBy
            trip = entry.trip
            tripTouched = true
            splitTouched = true

            let shares = entry.liveShares
            if !shares.isEmpty {
                includesMe = shares.contains { $0.isMine }
                participants = shares.compactMap { $0.isMine ? nil : $0.persona }
                let equal = SplitCalculator.equal(
                    total: entry.amountMinor,
                    participants: shares.map { $0.isMine ? nil : $0.persona?.id },
                    payer: entry.paidBy?.id
                ).map(\.amount)
                if equal != shares.map(\.amountMinor) {
                    splitMode = .custom
                }
                for share in shares {
                    let input = AmountInput(minor: share.amountMinor, currencyCode: currency)
                    customAmounts[share.isMine ? nil : share.persona?.id] = input.text
                }
            }
        }
        focus = .amount
    }

    /// A new expense defaults to the trip covering its day, split across the
    /// trip's members, until the user chooses otherwise.
    private func applyTripDefault() {
        guard !isEditing, !tripTouched else { return }
        let active = trips.filter { $0.covers(day) }.max { $0.startDayKey < $1.startDayKey }
        trip = active
        if !splitTouched {
            participants = active?.liveMembers ?? []
        }
    }

    private func save() {
        guard canSave else { return }
        let isExpense = kind == .expense
        let draft = EntryDraft(
            kind: kind,
            amountMinor: amount.minor,
            day: day,
            title: title,
            category: category,
            card: isExpense ? card : nil,
            trip: isExpense && !isRepeating ? trip : nil,
            paidBy: isExpense && !isRepeating ? paidBy : nil,
            shares: shareDrafts
        )

        switch mode {
        case .edit(let entry):
            store.updateEntry(entry, with: draft)
        case .new:
            if let frequency = repeatChoice.frequency {
                let fallback = category?.name ?? (isExpense ? "Recurring bill" : "Recurring income")
                let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                store.addRule(
                    title: name.isEmpty ? fallback : name,
                    kind: kind, amountMinor: amount.minor, frequency: frequency,
                    start: day, category: category, card: isExpense ? card : nil
                )
                RecurringPoster(store: store).run(today: today.key)
            } else {
                store.addEntry(draft)
            }
        }
        NotificationScheduler.shared.refresh(store: store, today: today.key)
        dismiss()
    }
}

/// The amount being typed, shown large with the currency symbol.
struct AmountInputText: View {
    let input: AmountInput
    var size: CGFloat = 54

    @Environment(\.currencyCode) private var currency

    var body: some View {
        Text(text)
            .font(.display(size, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(input.isEmpty ? Theme.textTertiary : Theme.textPrimary)
            .lineLimit(1)
            .minimumScaleFactor(0.4)
            .contentTransition(.numericText())
            .animation(.snappy(duration: 0.2), value: input.text)
            .accessibilityLabel("Amount \(text)")
    }

    private var text: String {
        let symbol = Money.symbol(for: currency)
        guard !input.isEmpty else { return "\(symbol)0" }
        let parts = input.text.split(separator: ".", omittingEmptySubsequences: false)
        let whole = Int(parts.first ?? "") ?? 0
        let grouped = whole.formatted(.number.grouping(.automatic))
        return parts.count > 1 ? "\(symbol)\(grouped).\(parts[1])" : "\(symbol)\(grouped)"
    }
}

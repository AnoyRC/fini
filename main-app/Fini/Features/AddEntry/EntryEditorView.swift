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
    case date, category, paidWith, split, trip, repeats, homeAmount
    var id: String { rawValue }
}

/// The add / edit sheet for an expense or income: a big amount, a title, and
/// a row of chips for everything else.
///
/// On a trip with its own currency the amount is typed in that currency. What
/// it cost in home currency then comes from one of three places: the trip's
/// forex (at what that forex cost), a figure the user types, or an estimate
/// that is flagged to be confirmed later. It is never an outside exchange rate.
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
    @Query(filter: LedgerEntry.live, sort: \LedgerEntry.createdAt, order: .reverse) private var allEntries: [LedgerEntry]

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
    /// Once the user edits the split, trip or payment source, defaults stop overriding it.
    @State private var splitTouched = false
    @State private var tripTouched = false
    @State private var sourceTouched = false

    // Foreign currency
    /// On a foreign trip, type this entry in home currency instead.
    @State private var usesHomeCurrency = false
    @State private var fromForex = false
    /// What a foreign amount cost in home currency, as typed.
    @State private var homeText = ""
    /// The typed home amount is the real charge, not a guess.
    @State private var homeIsFinal = false

    @State private var picker: EditorPicker?
    @State private var didLoad = false
    @FocusState private var focus: Field?

    private enum Field { case amount, title }

    private var editingEntry: LedgerEntry? {
        if case .edit(let entry) = mode { return entry }
        return nil
    }

    private var isEditing: Bool { editingEntry != nil }
    private var isRepeating: Bool { repeatChoice != .once }

    // MARK: Currency

    /// The trip's currency, when this entry is being typed in it.
    private var foreignCode: String? {
        guard kind == .expense, !isRepeating, !usesHomeCurrency,
              let code = trip?.currencyCode, code != currency else { return nil }
        return code
    }

    /// Whether the chosen trip has a currency of its own at all.
    private var tripHasForeignCurrency: Bool {
        guard kind == .expense, let code = trip?.currencyCode else { return false }
        return code != currency
    }

    /// The currency the big amount is typed in.
    private var entryCurrency: String { foreignCode ?? currency }

    /// The trip's forex, not counting the entry being edited.
    private var forex: ForexStatus? {
        guard let trip, foreignCode != nil else { return nil }
        return Calc.forexStatus(trip, entries: allEntries, excluding: editingEntry)
    }

    /// A guess at the home-currency cost, scaled from the user's own most
    /// recent real exchange in this currency: their forex purchases, or
    /// failing that the last confirmed entry.
    private var suggestedHomeMinor: Int? {
        guard let code = foreignCode, amount.minor > 0 else { return nil }
        if let forex, forex.boughtForeign > 0 {
            return (amount.minor * forex.cost + forex.boughtForeign / 2) / forex.boughtForeign
        }
        let reference = allEntries.first {
            $0.id != editingEntry?.id && !$0.isEstimate && $0.foreignCurrencyCode == code
                && ($0.foreignAmountMinor ?? 0) > 0 && $0.amountMinor > 0
        }
        guard let reference, let foreign = reference.foreignAmountMinor else { return nil }
        return (amount.minor * reference.amountMinor + foreign / 2) / foreign
    }

    /// What this entry is worth in home currency, and whether that is a guess.
    /// `nil` when a foreign amount has nothing to value it with yet.
    private var homeValue: (minor: Int, isEstimate: Bool)? {
        guard foreignCode != nil else { return (amount.minor, editingEntry?.isEstimate ?? false) }
        if fromForex, let forex {
            let value = Forex.bookValue(
                of: amount.minor, balanceForeign: forex.balanceForeign, bookValue: forex.bookValue
            )
            return (value, false)
        }
        // What someone else paid is between the two of you, not a bank charge to confirm.
        let needsConfirming = paidBy == nil
        let typed = Amounts.parse(homeText, currency: currency)
        if typed > 0 { return (typed, needsConfirming && !homeIsFinal) }
        if let suggested = suggestedHomeMinor { return (suggested, needsConfirming) }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            VStack(alignment: .leading, spacing: Theme.Space.s) {
                AmountInputText(input: amount, size: 54)
                    .environment(\.currencyCode, entryCurrency)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { focus = .amount }

                if let line = conversionLine {
                    Text(line)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.textSecondary)
                        .contentTransition(.numericText())
                }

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

            if let problem {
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
        .onChange(of: entryCurrency) { _, newValue in
            // The keypad follows the currency's decimals (none for yen, say).
            let digits = Money.fractionDigits(for: newValue)
            if amount.fractionDigits != digits { amount = AmountInput(fractionDigits: digits) }
            applySourceDefault()
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        .presentationBackground(Theme.surface)
        .presentationCornerRadius(Theme.Radius.floatingCard)
        #if os(macOS)
        .frame(width: 440, height: 700)
        #endif
    }

    /// One line under a foreign amount saying what it costs at home.
    private var conversionLine: String? {
        guard foreignCode != nil, amount.minor > 0, let value = homeValue else { return nil }
        if fromForex { return "\(money(value.minor, currency)) of your forex" }
        return value.isEstimate ? "≈ \(money(value.minor, currency)), to confirm later" : money(value.minor, currency)
    }

    // MARK: Top bar

    private var topBar: some View {
        ZStack {
            SegmentedPill(
                options: [(EntryKind.expense, "Expense"), (EntryKind.income, "Income")],
                selection: $kind
            )
            HStack {
                if let entry = editingEntry {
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

                if tripHasForeignCurrency, !isRepeating {
                    Chip(
                        symbol: "globe",
                        title: entryCurrency,
                        isActive: foreignCode != nil
                    ) {
                        withAnimation(.snappy) { usesHomeCurrency.toggle() }
                    }
                    .accessibilityLabel("Currency \(entryCurrency). Tap to switch")
                }

                Chip(
                    symbol: category?.symbol ?? "tag",
                    title: category?.name ?? "Category",
                    isActive: category != nil
                ) { open(.category) }

                if kind == .expense {
                    Chip(
                        symbol: paidWithSymbol,
                        title: paidWithTitle,
                        isActive: paidBy != nil || card != nil || fromForex
                    ) { open(.paidWith) }

                    if foreignCode != nil, !fromForex {
                        Chip(
                            symbol: "arrow.left.arrow.right",
                            title: homeChipTitle,
                            isActive: homeValue != nil
                        ) { open(.homeAmount) }
                    }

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

    private var paidWithSymbol: String {
        if fromForex { return "banknote.fill" }
        if paidBy != nil { return "person.fill" }
        return card != nil ? "creditcard.fill" : "building.columns.fill"
    }

    private var paidWithTitle: String {
        if fromForex { return "Forex" }
        if let paidBy { return "\(paidBy.name) paid" }
        return card?.name ?? "Bank"
    }

    private var homeChipTitle: String {
        guard let value = homeValue else { return "Add \(currency) amount" }
        return (value.isEstimate ? "≈ " : "") + money(value.minor, currency)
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
                fromForex: $fromForex,
                forexDetail: forexDetail,
                allowsPersonaPayer: !isRepeating
            ) {
                sourceTouched = true
                self.picker = nil
            }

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
            // Shares are typed in the same currency as the amount.
            .environment(\.currencyCode, entryCurrency)

        case .trip:
            TripPickerCard(trips: trips, today: today.key, selection: $trip) { picked in
                tripTouched = true
                usesHomeCurrency = false
                if !splitTouched {
                    participants = picked?.liveMembers ?? []
                }
                applySourceDefault()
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

        case .homeAmount:
            HomeAmountCard(
                foreignText: Money.format(minor: amount.minor, currencyCode: entryCurrency),
                suggestedMinor: suggestedHomeMinor,
                canBeFinal: paidBy == nil,
                text: $homeText,
                isFinal: $homeIsFinal
            ) { self.picker = nil }
        }
    }

    /// "$470 left", shown on the forex option; nil when forex isn't a choice.
    private var forexDetail: String? {
        guard let code = foreignCode, let forex else { return nil }
        if forex.balanceForeign <= 0 {
            return forex.boughtForeign > 0 ? "None left" : "None bought yet"
        }
        return "\(Money.format(minor: forex.balanceForeign, currencyCode: code)) left"
    }

    // MARK: Split maths

    /// Everyone in the split, the user first. Empty when it isn't split.
    private var splitPeople: [Persona?] {
        guard kind == .expense, !isRepeating, !participants.isEmpty else { return [] }
        return (includesMe ? [nil] : []) + participants.map { Optional($0) }
    }

    /// Shares in the currency the amount was typed in.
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
                    amountMinor: Amounts.parse(customAmounts[person?.id] ?? "", currency: entryCurrency)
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
        let text = Money.format(minor: abs(remainder), currencyCode: entryCurrency)
        if remainder > 0 { return "\(text) of the split is still unassigned." }
        if remainder < 0 { return "The split adds up to \(text) too much." }
        return nil
    }

    /// Anything that stops the entry being saved, as a sentence for the user.
    private var problem: String? {
        guard amount.minor > 0 else { return nil }
        if let code = foreignCode {
            if fromForex, let forex, amount.minor > forex.balanceForeign {
                let left = Money.format(minor: max(forex.balanceForeign, 0), currencyCode: code)
                return forex.balanceForeign > 0
                    ? "Only \(left) of forex is left on this trip."
                    : "This trip has no forex left. Buy some from the trip's page, or choose another way to pay."
            }
            if homeValue == nil {
                return "Add what this cost in \(currency). A rough figure is fine; you can confirm it later."
            }
        }
        return splitProblem
    }

    // MARK: Load and save

    private var saveTitle: String {
        if isEditing { return "Save" }
        return isRepeating ? "Add and repeat" : "Add"
    }

    private var canSave: Bool {
        amount.minor > 0 && problem == nil
    }

    private func load() {
        guard !didLoad else { return }
        didLoad = true

        switch mode {
        case .new(let newKind, let newDay, let newTrip):
            kind = newKind
            day = newDay
            if let newTrip {
                trip = newTrip
                tripTouched = true
                participants = newTrip.liveMembers
            } else {
                applyTripDefault()
            }
            amount = AmountInput(fractionDigits: Money.fractionDigits(for: entryCurrency))
            applySourceDefault()

        case .edit(let entry):
            kind = entry.kind
            day = entry.day
            title = entry.title
            category = entry.category
            card = entry.card
            paidBy = entry.paidBy
            trip = entry.trip
            tripTouched = true
            splitTouched = true
            sourceTouched = true

            // An entry made in the trip's currency is edited in it.
            let foreign = entry.foreignAmountMinor
            let isForeign = foreign != nil && entry.foreignCurrencyCode == entry.trip?.currencyCode
                && entry.foreignCurrencyCode != currency
            usesHomeCurrency = !isForeign
            if isForeign, let foreign, let code = entry.foreignCurrencyCode {
                amount = AmountInput(minor: foreign, currencyCode: code)
                fromForex = entry.fromForex
                if !entry.fromForex {
                    homeText = Amounts.text(minor: entry.amountMinor, currency: currency)
                    homeIsFinal = !entry.isEstimate
                }
            } else {
                amount = AmountInput(minor: entry.amountMinor, currencyCode: currency)
            }

            let shares = entry.liveShares
            if !shares.isEmpty {
                includesMe = shares.contains { $0.isMine }
                participants = shares.compactMap { $0.isMine ? nil : $0.persona }
                // Stored shares are in home currency; show them in the typed one.
                let stored = shares.map { Share(personaID: $0.isMine ? nil : $0.persona?.id, amount: $0.amountMinor) }
                let shown = isForeign ? SplitCalculator.rescale(stored, to: amount.minor) : stored
                let equal = SplitCalculator.equal(
                    total: amount.minor, participants: stored.map(\.personaID), payer: entry.paidBy?.id
                ).map(\.amount)
                if equal != shown.map(\.amount) {
                    splitMode = .custom
                }
                for share in shown {
                    customAmounts[share.personaID] = AmountInput(minor: share.amount, currencyCode: entryCurrency).text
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
        applySourceDefault()
    }

    /// On a foreign trip a new expense defaults to forex when there is some.
    /// Forex only applies while the amount is in the trip's currency.
    private func applySourceDefault() {
        guard foreignCode != nil else {
            fromForex = false
            return
        }
        guard !isEditing, !sourceTouched else { return }
        fromForex = (forex?.balanceForeign ?? 0) > 0
        if fromForex {
            card = nil
            paidBy = nil
        }
    }

    private func save() {
        guard canSave, let value = homeValue else { return }
        let isExpense = kind == .expense
        let isForeign = foreignCode != nil
        let usesForex = isForeign && fromForex

        // Shares were typed in the entry's currency; they are stored in home currency.
        var shares = shareDrafts
        if isForeign, !shares.isEmpty {
            let scaled = SplitCalculator.rescale(
                shares.map { Share(personaID: $0.persona?.id, amount: $0.amountMinor) }, to: value.minor
            )
            shares = zip(shares, scaled).map { ShareDraft(persona: $0.persona, amountMinor: $1.amount) }
        }

        let draft = EntryDraft(
            kind: kind,
            amountMinor: value.minor,
            day: day,
            title: title,
            category: category,
            card: isExpense && !usesForex ? card : nil,
            trip: isExpense && !isRepeating ? trip : nil,
            paidBy: isExpense && !isRepeating && !usesForex ? paidBy : nil,
            shares: shares,
            foreignAmountMinor: isForeign ? amount.minor : nil,
            foreignCurrencyCode: foreignCode,
            isEstimate: value.isEstimate,
            fromForex: usesForex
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

/// Asks what a foreign amount cost in home currency, for anything not paid
/// from forex. Leaving it as an estimate flags the entry to be confirmed later.
struct HomeAmountCard: View {
    let foreignText: String
    let suggestedMinor: Int?
    /// False when someone else paid: there is no bank charge to wait for.
    let canBeFinal: Bool
    @Binding var text: String
    @Binding var isFinal: Bool
    let onDone: () -> Void

    @Environment(\.currencyCode) private var currency

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FloatingCardTitle(title: "\(foreignText) in \(currency)")

            VStack(alignment: .leading, spacing: Theme.Space.m) {
                FieldGroup {
                    AmountFieldRow(title: "Cost in \(currency)", text: $text)
                    if canBeFinal {
                        RowDivider()
                        ToggleRow(title: "This is the real charge", isOn: $isFinal)
                    }
                }
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Theme.Space.l)

            PrimaryButton(title: "Done") {
                Keyboard.dismiss()
                onDone()
            }
            .padding(Theme.Space.xl)
        }
    }

    private var note: String {
        var lines: [String] = []
        if let suggestedMinor {
            lines.append("Left blank, fini uses \(money(suggestedMinor, currency)), going by what your own forex cost.")
        } else {
            lines.append("fini has nothing to estimate from yet, so type a rough figure.")
        }
        if canBeFinal {
            lines.append("Your bank adds its own charges, so unless you mark it as the real charge it stays \"to confirm\" until you enter the amount from your statement.")
        }
        return lines.joined(separator: " ")
    }
}

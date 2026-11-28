import FiniCore
import SwiftUI

/// A grid of categories to pick from.
struct CategoryPickerCard: View {
    let categories: [SpendCategory]
    @Binding var selection: SpendCategory?
    let onDone: () -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: Theme.Space.s), count: 4)

    var body: some View {
        VStack(spacing: 0) {
            FloatingCardTitle(title: "Category")
            LazyVGrid(columns: columns, spacing: Theme.Space.m) {
                ForEach(categories) { category in
                    let isSelected = selection?.id == category.id
                    Button {
                        selection = isSelected ? nil : category
                        onDone()
                    } label: {
                        VStack(spacing: 6) {
                            IconBadge(symbol: category.symbol, color: category.color, size: 48)
                                .overlay {
                                    if isSelected {
                                        Circle().stroke(Theme.textPrimary, lineWidth: 2)
                                    }
                                }
                            Text(category.name)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(isSelected ? Theme.textPrimary : Theme.textSecondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, Theme.Space.l)
            .padding(.bottom, Theme.Space.xl)
        }
    }
}

/// Chooses what paid for an expense: the trip's forex, the bank, a card, or
/// another person. Exactly one of them.
struct PaidWithPickerCard: View {
    let cards: [CreditCard]
    let personas: [Persona]
    @Binding var card: CreditCard?
    @Binding var paidBy: Persona?
    @Binding var fromForex: Bool
    /// What's left of the trip's forex, e.g. "$470 left". Nil hides the option.
    var forexDetail: String?
    /// Recurring bills can only be paid by the user.
    var allowsPersonaPayer: Bool = true
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            FloatingCardTitle(title: "Paid with")
            ScrollView {
                VStack(spacing: 2) {
                    if let forexDetail {
                        RadioRow(
                            title: "Forex",
                            subtitle: forexDetail,
                            symbol: "banknote.fill",
                            symbolColor: Color(hex: "3E9BFF"),
                            isSelected: fromForex
                        ) {
                            fromForex = true
                            card = nil
                            paidBy = nil
                            onDone()
                        }
                    }

                    RadioRow(
                        title: "Bank",
                        subtitle: "Comes straight out of your balance",
                        symbol: "building.columns.fill",
                        isSelected: paidBy == nil && card == nil && !fromForex
                    ) {
                        fromForex = false
                        card = nil
                        paidBy = nil
                        onDone()
                    }

                    ForEach(cards) { option in
                        RadioRow(
                            title: option.name,
                            subtitle: option.last4.isEmpty ? "Credit card" : "Card ending \(option.last4)",
                            symbol: "creditcard.fill",
                            symbolColor: Color(hex: option.colorHex),
                            isSelected: paidBy == nil && card?.id == option.id && !fromForex
                        ) {
                            fromForex = false
                            card = option
                            paidBy = nil
                            onDone()
                        }
                    }

                    if allowsPersonaPayer, !personas.isEmpty {
                        SectionLabel(text: "Someone else paid")
                            .padding(.horizontal, Theme.Space.l)
                            .padding(.top, Theme.Space.l)
                            .padding(.bottom, Theme.Space.xs)
                        ForEach(personas) { persona in
                            RadioRow(
                                title: persona.name,
                                subtitle: "You'll owe them your share",
                                symbol: "person.fill",
                                symbolColor: persona.color,
                                isSelected: paidBy?.id == persona.id && !fromForex
                            ) {
                                fromForex = false
                                paidBy = persona
                                card = nil
                                onDone()
                            }
                        }
                    }

                    if cards.isEmpty {
                        Text("Add your credit cards under Cards to pay with them here.")
                            .font(.footnote)
                            .foregroundStyle(Theme.textTertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, Theme.Space.l)
                            .padding(.top, Theme.Space.m)
                    }
                }
                .padding(.horizontal, Theme.Space.s)
                .padding(.bottom, Theme.Space.l)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 420)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Chooses which trip an expense belongs to.
struct TripPickerCard: View {
    let trips: [Trip]
    let today: DayKey
    @Binding var selection: Trip?
    let onPick: (Trip?) -> Void

    var body: some View {
        VStack(spacing: 0) {
            FloatingCardTitle(title: "Trip")
            ScrollView {
                VStack(spacing: 2) {
                    RadioRow(title: "No trip", symbol: "minus.circle", isSelected: selection == nil) {
                        selection = nil
                        onPick(nil)
                    }
                    ForEach(trips) { trip in
                        RadioRow(
                            title: trip.emoji.isEmpty ? trip.name : "\(trip.emoji) \(trip.name)",
                            subtitle: trip.dateRangeLabel(today: today),
                            symbol: "airplane",
                            symbolColor: Color(hex: "3E9BFF"),
                            isSelected: selection?.id == trip.id
                        ) {
                            selection = trip
                            onPick(trip)
                        }
                    }
                }
                .padding(.horizontal, Theme.Space.s)
                .padding(.bottom, Theme.Space.l)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 380)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension Trip {
    /// "Since 28 Nov", "20 Nov – 25 Nov", or "Ended 25 Nov".
    func dateRangeLabel(today: DayKey) -> String {
        let start = DayKey(startDayKey)
        guard let endDayKey else {
            return start > today ? "Starts \(start.shortDate)" : "Since \(start.shortDate)"
        }
        let end = DayKey(endDayKey)
        return start == end ? start.shortDate : "\(start.shortDate) – \(end.shortDate)"
    }

    func isActive(on day: DayKey) -> Bool { covers(day) }
}

/// Chooses who shares an expense and how much each person's part is.
struct SplitEditorCard: View {
    let total: Int
    let personas: [Persona]
    let payer: Persona?
    @Binding var includesMe: Bool
    @Binding var participants: [Persona]
    @Binding var mode: SplitMode
    @Binding var customAmounts: [UUID?: String]
    let onChange: () -> Void
    let onDone: () -> Void

    @Environment(FiniStore.self) private var store
    @Environment(\.currencyCode) private var currency
    @State private var newName = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            FloatingCardTitle(title: "Split")

            SegmentedPill(
                options: [(SplitMode.equal, "Equally"), (SplitMode.custom, "Custom amounts")],
                selection: Binding(
                    get: { mode },
                    set: { newValue in
                        if newValue == .custom, mode == .equal { fillCustomFromEqual() }
                        mode = newValue
                        onChange()
                    }
                )
            )
            .padding(.bottom, Theme.Space.m)

            ScrollView {
                VStack(spacing: 2) {
                    personRow(name: "Me", badge: "🙂", color: Theme.textSecondary, id: nil, isIn: includesMe) {
                        includesMe.toggle()
                        changed()
                    }
                    ForEach(personas) { persona in
                        personRow(
                            name: persona.name, badge: persona.badgeText, color: persona.color,
                            id: persona.id, isIn: participants.contains { $0.id == persona.id }
                        ) {
                            toggle(persona)
                        }
                    }

                    HStack(spacing: Theme.Space.m) {
                        Image(systemName: "plus")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 36, height: 36)
                            .background(Theme.chip, in: Circle())
                        TextField("Add a person", text: $newName)
                            .textFieldStyle(.plain)
                            .font(.body)
                            .focused($nameFocused)
                            .submitLabel(.done)
                            .onSubmit(addPerson)
                        if !newName.trimmingCharacters(in: .whitespaces).isEmpty {
                            PillButton(title: "Add", tint: Theme.textPrimary, action: addPerson)
                        }
                    }
                    .padding(.horizontal, Theme.Space.l)
                    .frame(minHeight: 52)
                }
                .padding(.horizontal, Theme.Space.s)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 300)
            .fixedSize(horizontal: false, vertical: true)

            Text(footer)
                .font(.footnote.weight(.medium))
                .foregroundStyle(footerIsWarning ? Theme.accent : Theme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Space.xl)
                .padding(.top, Theme.Space.m)

            PrimaryButton(title: "Done") {
                Keyboard.dismiss()
                onDone()
            }
            .padding(Theme.Space.xl)
        }
    }

    // MARK: Rows

    private func personRow(
        name: String, badge: String, color: Color, id: UUID?, isIn: Bool, toggle: @escaping () -> Void
    ) -> some View {
        HStack(spacing: Theme.Space.m) {
            Button(action: toggle) {
                HStack(spacing: Theme.Space.m) {
                    IconBadge(text: badge, color: color, size: 36)
                        .opacity(isIn ? 1 : 0.4)
                    Text(name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(isIn ? Theme.textPrimary : Theme.textTertiary)
                    if payer?.id == id, id != nil {
                        Text("paid")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(name), \(isIn ? "included" : "not included")")

            if isIn {
                if mode == .custom {
                    TextField("0", text: customBinding(id))
                        .textFieldStyle(.plain)
                        .multilineTextAlignment(.trailing)
                        .font(.body.weight(.semibold))
                        .monospacedDigit()
                        .frame(width: 96)
                        .padding(.horizontal, 10)
                        .frame(height: 36)
                        .background(Theme.chip, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        #if os(iOS)
                        .keyboardType(.decimalPad)
                        #endif
                } else {
                    Text(money(equalShare(for: id), currency))
                        .font(.body.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.textPrimary)
                }
            } else {
                Image(systemName: "circle")
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(.horizontal, Theme.Space.l)
        .frame(minHeight: 52)
    }

    // MARK: Logic

    private var people: [UUID?] {
        (includesMe ? [nil] : []) + participants.map { Optional($0.id) }
    }

    private func equalShare(for id: UUID?) -> Int {
        let ids = people
        let shares = SplitCalculator.equal(total: total, participants: ids, payer: payer?.id)
        guard let index = ids.firstIndex(of: id) else { return 0 }
        return shares[index].amount
    }

    private var customTotal: Int {
        people.reduce(0) { $0 + SplitEditorCard.parse(customAmounts[$1] ?? "", currency: currency) }
    }

    private var footerIsWarning: Bool {
        mode == .custom && !participants.isEmpty && customTotal != total
    }

    private var footer: String {
        if participants.isEmpty {
            return "Pick who shared this. With nobody picked, it's all yours."
        }
        let count = people.count
        switch mode {
        case .equal:
            return "\(money(total, currency)) split \(count) ways"
        case .custom:
            let remainder = total - customTotal
            if remainder > 0 { return "\(money(remainder, currency)) still to assign" }
            if remainder < 0 { return "\(money(-remainder, currency)) too much" }
            return "Adds up to \(money(total, currency))"
        }
    }

    private func toggle(_ persona: Persona) {
        if let index = participants.firstIndex(where: { $0.id == persona.id }) {
            participants.remove(at: index)
        } else {
            participants.append(persona)
        }
        changed()
    }

    private func changed() {
        if mode == .custom { fillMissingCustomAmounts() }
        onChange()
    }

    private func addPerson() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let persona = store.addPersona(name: name)
        participants.append(persona)
        newName = ""
        nameFocused = false
        changed()
    }

    private func customBinding(_ id: UUID?) -> Binding<String> {
        Binding(
            get: { customAmounts[id] ?? "" },
            set: {
                customAmounts[id] = $0
                onChange()
            }
        )
    }

    /// Switching to custom starts from the equal split.
    private func fillCustomFromEqual() {
        let ids = people
        let shares = SplitCalculator.equal(total: total, participants: ids, payer: payer?.id)
        for (id, share) in zip(ids, shares) {
            customAmounts[id] = AmountInput(minor: share.amount, currencyCode: currency).text
        }
    }

    private func fillMissingCustomAmounts() {
        for id in people where customAmounts[id] == nil {
            customAmounts[id] = ""
        }
    }

    /// Reads a typed amount into minor units.
    static func parse(_ text: String, currency: String) -> Int {
        Amounts.parse(text, currency: currency)
    }
}

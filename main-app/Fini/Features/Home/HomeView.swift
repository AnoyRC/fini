import FiniCore
import SwiftData
import SwiftUI

/// The main screen: the date header and week strip, how much is left this
/// month, anything that needs attention, and the selected day's entries.
struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(Today.self) private var today
    @Environment(FiniStore.self) private var store
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.currencyCode) private var currency

    @Query(filter: Profile.live) private var profiles: [Profile]
    @Query(filter: LedgerEntry.live, sort: \LedgerEntry.createdAt, order: .reverse) private var entries: [LedgerEntry]
    @Query(filter: RecurringRule.live) private var rules: [RecurringRule]
    @Query(filter: CreditCard.live, sort: \CreditCard.createdAt) private var cards: [CreditCard]
    @Query(filter: Persona.live, sort: \Persona.createdAt) private var personas: [Persona]
    @Query(filter: Trip.live, sort: \Trip.startDayKey, order: .reverse) private var trips: [Trip]

    private var isCompact: Bool { sizeClass == .compact }

    var body: some View {
        @Bindable var app = app
        let summary = Calc.budget(
            profile: profiles.first, entries: entries, rules: rules, cards: cards,
            personas: personas, today: today.key
        )
        let dayEntries = entries.filter { $0.dayKey == app.selectedDay.value }

        ZStack {
            Theme.background.ignoresSafeArea()

            List {
                Group {
                    header
                    WeekStrip(selection: $app.selectedDay, today: today.key)
                        .padding(.top, Theme.Space.s)
                    HeroView(summary: summary) { app.showsBreakdown = true }
                        .padding(.horizontal, Theme.Space.xl)
                        .padding(.top, Theme.Space.xl)
                    attentionRows(summary: summary)
                    dayHeader(dayEntries)
                }
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

                if dayEntries.isEmpty {
                    emptyDay
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(dayEntries) { entry in
                        EntryRow(entry: entry)
                            .contentShape(Rectangle())
                            .onTapGesture { open(entry) }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    withAnimation { store.deleteEntry(entry) }
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                            .contextMenu {
                                if entry.kind == .expense || entry.kind == .income {
                                    Button("Edit", systemImage: "pencil") { open(entry) }
                                }
                                Button("Delete", systemImage: "trash", role: .destructive) {
                                    withAnimation { store.deleteEntry(entry) }
                                }
                            }
                            .listRowInsets(EdgeInsets(top: 0, leading: Theme.Space.xl, bottom: 0, trailing: Theme.Space.xl))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .frame(maxWidth: Theme.contentMaxWidth)
            .safeAreaInset(edge: .bottom) {
                FloatingBar(showsMenu: isCompact)
                    .frame(maxWidth: Theme.contentMaxWidth)
                    .background(alignment: .bottom) {
                        // A soft fade so entries scrolling underneath stay readable.
                        LinearGradient(
                            colors: [Theme.background.opacity(0), Theme.background.opacity(0.92)],
                            startPoint: .top, endPoint: .bottom
                        )
                        .frame(height: 120)
                        .ignoresSafeArea(edges: .bottom)
                        .allowsHitTesting(false)
                    }
            }
        }
        .floatingCard(isPresented: $app.showsCalendar) {
            CalendarCard(
                selection: $app.selectedDay,
                today: today.key,
                markedDays: Set(entries.map(\.dayKey))
            ) {
                app.showsCalendar = false
            }
        }
        .floatingCard(isPresented: $app.showsBreakdown) {
            BreakdownCard(summary: summary) {
                app.open(.breakdown, compact: isCompact)
            }
        }
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
    }

    // MARK: Header

    private var header: some View {
        let day = app.selectedDay
        let isToday = day == today.key
        return HStack(alignment: .center) {
            HStack(spacing: 10) {
                Text("\(day.day)")
                    .font(.display(54, weight: .heavy))
                    .foregroundStyle(Theme.textPrimary)
                    .contentTransition(.numericText(value: Double(day.ordinal)))
                if isToday {
                    Circle()
                        .fill(Theme.accent)
                        .frame(width: 16, height: 16)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.3), value: day)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isToday ? "Today, \(day.monthAndDay)" : day.monthAndDay)

            Spacer()

            Button {
                app.showsCalendar = true
            } label: {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(day.weekdayName)
                        .foregroundStyle(Theme.textSecondary)
                    Text(day.monthAndDay)
                        .foregroundStyle(Theme.textTertiary)
                }
                .font(.title3.weight(.medium))
                .contentTransition(.numericText())
                .animation(.snappy(duration: 0.3), value: day)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open calendar")
        }
        .padding(.horizontal, Theme.Space.xl)
        .padding(.top, Theme.Space.l)
    }

    // MARK: Things that need attention

    @ViewBuilder
    private func attentionRows(summary: BudgetSummary) -> some View {
        let dueCards = cards
            .map { ($0, Calc.cardStatus($0, entries: entries, today: today.key)) }
            .filter { $0.1.remainingToPay > 0 && $0.1.daysUntilDue <= 7 }
        let activeTrip = trips.filter { $0.covers(today.key) }.max { $0.startDayKey < $1.startDayKey }
        let hasPeople = summary.owedToMe > 0 || summary.iOwe > 0

        if !dueCards.isEmpty || activeTrip != nil || hasPeople {
            VStack(spacing: Theme.Space.s) {
                if let trip = activeTrip {
                    let tripTotal = Calc.tripSummary(trip, entries: entries).total
                    AttentionRow(
                        symbol: "airplane",
                        tint: Color(hex: "3E9BFF"),
                        title: trip.emoji.isEmpty ? trip.name : "\(trip.emoji) \(trip.name)",
                        detail: "Day \(DayKey(trip.startDayKey).days(until: today.key) + 1) · \(money(tripTotal, currency)) so far"
                    ) {
                        app.open(.trips, compact: isCompact)
                    }
                }
                ForEach(dueCards, id: \.0.id) { card, status in
                    AttentionRow(
                        symbol: "creditcard.fill",
                        tint: status.daysUntilDue < 0 ? Theme.accent : Theme.warning,
                        title: "\(card.name) · \(money(status.remainingToPay, currency))",
                        detail: status.daysUntilDue < 0
                            ? "Overdue since \(status.dueDate.shortDate)"
                            : "Due \(status.dueDate.distanceLabel(from: today.key))"
                    ) {
                        app.open(.cards, compact: isCompact)
                    }
                }
                if hasPeople {
                    AttentionRow(
                        symbol: "person.2.fill",
                        tint: Theme.positive,
                        title: peopleTitle(summary),
                        detail: "Tap to settle up"
                    ) {
                        app.open(.people, compact: isCompact)
                    }
                }
            }
            .padding(.horizontal, Theme.Space.xl)
            .padding(.top, Theme.Space.l)
        }
    }

    private func peopleTitle(_ summary: BudgetSummary) -> String {
        var parts: [String] = []
        if summary.owedToMe > 0 { parts.append("You're owed \(money(summary.owedToMe, currency))") }
        if summary.iOwe > 0 { parts.append("You owe \(money(summary.iOwe, currency))") }
        return parts.joined(separator: " · ")
    }

    // MARK: Day list

    private func dayHeader(_ dayEntries: [LedgerEntry]) -> some View {
        let spent = dayEntries.reduce(0) { $0 + $1.snapshot.myShare }
        return HStack(alignment: .firstTextBaseline) {
            Text(app.selectedDay.relativeLabel(today: today.key))
                .font(.headline)
                .foregroundStyle(Theme.textPrimary)
            Spacer()
            if spent > 0 {
                Text("\(money(spent, currency)) spent")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.textSecondary)
                    .contentTransition(.numericText(value: Double(spent)))
            }
        }
        .padding(.horizontal, Theme.Space.xl)
        .padding(.top, Theme.Space.xxl)
        .padding(.bottom, Theme.Space.s)
    }

    private var emptyDay: some View {
        let isFuture = app.selectedDay > today.key
        return Text(isFuture ? "Nothing planned for this day." : "Nothing logged. Tap + to add what you spent.")
            .font(.subheadline)
            .foregroundStyle(Theme.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.Space.xl)
            .padding(.top, Theme.Space.s)
    }

    private func open(_ entry: LedgerEntry) {
        guard entry.kind == .expense || entry.kind == .income else { return }
        app.edit(entry)
    }
}

// MARK: - Hero

/// "Left this month": the headline figure with the daily allowance beneath.
struct HeroView: View {
    let summary: BudgetSummary
    let onTap: () -> Void

    @Environment(\.currencyCode) private var currency

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                HStack(spacing: 6) {
                    SectionLabel(text: "Left this month")
                        .fixedSize()
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Theme.textTertiary)
                    Spacer()
                }

                AmountText(
                    minor: summary.left,
                    size: 46,
                    color: summary.left < 0 ? Theme.accent : Theme.textPrimary
                )

                Text(allowanceLine)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.textSecondary)
                    .contentTransition(.numericText(value: Double(summary.dailyAllowance)))

                HStack(spacing: Theme.Space.s) {
                    stat("In bank", summary.bankBalance)
                    stat("Spent", summary.spentThisCycle)
                    stat("Today", summary.spentToday)
                }
                .padding(.top, Theme.Space.s)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows the breakdown")
    }

    private var allowanceLine: String {
        let days = summary.daysRemaining
        let dayWord = days == 1 ? "day" : "days"
        if summary.left < 0 {
            return "Over by \(money(-summary.left, currency)) · \(days) \(dayWord) left"
        }
        // Shown in whole units: nobody budgets a day to the paisa.
        let scale = Money.scale(for: currency)
        let allowance = summary.dailyAllowance / scale * scale
        return "\(money(allowance, currency)) a day · \(days) \(dayWord) left"
    }

    private func stat(_ title: String, _ minor: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(Theme.textTertiary)
            Text(money(minor, currency))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText(value: Double(minor)))
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .animation(.snappy, value: minor)
    }
}

/// A tappable line on Home for something that needs attention.
struct AttentionRow: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.m) {
                IconBadge(symbol: symbol, color: tint, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Chevron()
            }
            .padding(.horizontal, Theme.Space.m)
            .padding(.vertical, 10)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Entry row

/// One ledger entry in a list.
struct EntryRow: View {
    let entry: LedgerEntry
    /// Show the date under the title (used outside Home's per-day list).
    var showsDay: Bool = false

    @Environment(\.currencyCode) private var currency

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            IconBadge(symbol: symbol, color: tint, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: Theme.Space.s)
            VStack(alignment: .trailing, spacing: 2) {
                Text(amountText)
                    .font(.body.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(amountColor)
                if let secondary = secondaryAmount {
                    Text(secondary)
                        .font(.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch entry.kind {
        case .expense, .income: entry.category?.symbol ?? (entry.kind == .income ? "arrow.down.left" : "circle.dashed")
        case .cardPayment: "creditcard.fill"
        case .settlement: "arrow.left.arrow.right"
        case .adjustment: "slider.horizontal.3"
        }
    }

    private var tint: Color {
        switch entry.kind {
        case .expense, .income: entry.category?.color ?? Theme.textSecondary
        case .cardPayment: entry.card.map { Color(hex: $0.colorHex) } ?? Theme.textSecondary
        case .settlement: entry.direction == .inflow ? Theme.positive : Theme.textSecondary
        case .adjustment: Theme.textSecondary
        }
    }

    private var title: String {
        if !entry.title.isEmpty { return entry.title }
        switch entry.kind {
        case .expense: return entry.category?.name ?? "Expense"
        case .income: return entry.category?.name ?? "Income"
        case .cardPayment: return "Card payment"
        case .settlement: return "Settlement"
        case .adjustment: return "Balance correction"
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if showsDay { parts.append(entry.day.shortDate) }
        switch entry.kind {
        case .expense:
            if !entry.title.isEmpty, let category = entry.category { parts.append(category.name) }
            if let payer = entry.paidBy {
                parts.append("\(payer.name) paid")
            } else if let card = entry.card {
                parts.append(card.name)
            }
            let others = entry.liveShares.filter { !$0.isMine }.count
            if others > 0 { parts.append("Split with \(others)") }
            if let trip = entry.trip { parts.append(trip.emoji.isEmpty ? trip.name : "\(trip.emoji) \(trip.name)") }
            if entry.recurringRule != nil { parts.append("Recurring") }
        case .income:
            if !entry.title.isEmpty, let category = entry.category { parts.append(category.name) }
            if entry.recurringRule != nil { parts.append("Recurring") }
        case .cardPayment:
            parts.append("From bank")
        case .settlement:
            if let trip = entry.trip { parts.append(trip.name) }
        case .adjustment:
            break
        }
        return parts.joined(separator: " · ")
    }

    private var amountText: String {
        let snapshot = entry.snapshot
        switch entry.kind {
        case .expense:
            return money(snapshot.myShare, currency)
        case .income:
            return "+\(money(entry.amountMinor, currency))"
        case .cardPayment:
            return money(entry.amountMinor, currency)
        case .settlement, .adjustment:
            return entry.direction == .inflow
                ? "+\(money(entry.amountMinor, currency))"
                : "−\(money(entry.amountMinor, currency))"
        }
    }

    private var amountColor: Color {
        switch entry.kind {
        case .income: Theme.positive
        case .settlement, .adjustment: entry.direction == .inflow ? Theme.positive : Theme.textPrimary
        case .cardPayment: Theme.textSecondary
        case .expense: Theme.textPrimary
        }
    }

    /// For a split expense: the full bill, shown under the user's share.
    private var secondaryAmount: String? {
        guard entry.kind == .expense, entry.snapshot.myShare != entry.amountMinor else { return nil }
        return "of \(money(entry.amountMinor, currency))"
    }
}

// MARK: - Floating bar

/// The three floating buttons at the bottom of Home.
struct FloatingBar: View {
    /// The menu button is only needed where there is no sidebar.
    let showsMenu: Bool

    @Environment(AppModel.self) private var app
    @Environment(Today.self) private var today

    var body: some View {
        let isToday = app.selectedDay == today.key
        GlassEffectContainer {
            HStack {
                if showsMenu {
                    CircleButton(symbol: "circle.grid.2x2.fill", label: "Menu") {
                        app.openHub()
                    }
                } else {
                    Color.clear.frame(width: 52, height: 52)
                }

                Spacer()

                Button {
                    app.newEntry()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 96, height: 56)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Capsule())
                .keyboardShortcut("n", modifiers: .command)
                .accessibilityLabel("Add entry")

                Spacer()

                CircleButton(
                    symbol: isToday ? "calendar" : "arrow.left",
                    label: isToday ? "Calendar" : "Back to today"
                ) {
                    if isToday {
                        app.showsCalendar = true
                    } else {
                        withAnimation(.snappy) { app.selectedDay = today.key }
                    }
                }
            }
        }
        .padding(.horizontal, Theme.Space.xl)
        .padding(.top, Theme.Space.s)
        .padding(.bottom, Theme.Space.s)
    }
}

// MARK: - Breakdown card

/// The headline worked out line by line, in a floating card.
struct BreakdownCard: View {
    let summary: BudgetSummary
    let onSeeMore: () -> Void

    @Environment(\.currencyCode) private var currency

    var body: some View {
        VStack(spacing: 0) {
            FloatingCardTitle(title: "Left this month")

            VStack(spacing: 0) {
                line("In bank", summary.bankBalance, signed: false)
                if summary.cardOwed != 0 {
                    line("Owed on cards", -summary.cardOwed)
                }
                if summary.owedToMe != 0 {
                    line("People owe you", summary.owedToMe)
                }
                if summary.iOwe != 0 {
                    line("You owe people", -summary.iOwe)
                }
                if summary.incomeExpected != 0 {
                    line("Income still to come", summary.incomeExpected)
                }
                if summary.billsAhead != 0 {
                    line("Bills still to come", -summary.billsAhead)
                }
                RowDivider().padding(.vertical, Theme.Space.s)
                HStack {
                    Text("Left")
                        .font(.headline)
                        .foregroundStyle(Theme.textPrimary)
                    Spacer()
                    AmountText(minor: summary.left, size: 22, color: summary.left < 0 ? Theme.accent : Theme.textPrimary)
                }
                .padding(.vertical, Theme.Space.s)

                Text(footnote)
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, Theme.Space.xs)
            }
            .padding(.horizontal, Theme.Space.xl)

            PrimaryButton(title: "See spending by category", action: onSeeMore)
                .padding(Theme.Space.xl)
        }
    }

    private var footnote: String {
        let cycle = summary.cycle
        return "\(cycle.start.shortDate) – \(cycle.end.shortDate) · spent \(money(summary.spentThisCycle, currency)) so far"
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
        .padding(.vertical, 9)
    }
}

import FiniCore
import SwiftData
import SwiftUI

/// Per-frame scroll and drag state for Home. It lives outside `HomeView`'s own
/// state so that following a pull doesn't re-run the budget maths.
@MainActor
@Observable
final class HomePull {
    /// How far the list is pulled past its top, in points.
    var overscroll: CGFloat = 0
    /// How far it was pulled at the moment it was let go to lower the card.
    var released: CGFloat = 0
    /// How far the lowered card has been dragged back up (negative: further down).
    var lift: CGFloat = 0
}

/// The main screen: the date header and week strip stay put while how much is
/// left, anything that needs attention and the selected day's entries scroll
/// beneath. Pulling the list down lowers it into a card and shows a greeting.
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

    @State private var pull = HomePull()
    /// The list is lowered into a card and the greeting shows above it.
    @State private var isOverview = false
    /// The entry whose actions card is open.
    @State private var actionEntry: LedgerEntry?

    private var isCompact: Bool { sizeClass == .compact }

    private static let topID = "home-top"
    /// How far past the top the list must be pulled to lower it.
    private static let pullThreshold: CGFloat = 56
    private static let overviewSpring = Animation.spring(duration: 0.5, bounce: 0.18)

    var body: some View {
        @Bindable var app = app
        let summary = Calc.budget(
            profile: profiles.first, entries: entries, rules: rules, cards: cards,
            personas: personas, today: today.key
        )
        let dayEntries = entries.filter { $0.dayKey == app.selectedDay.value }
        let attention = attention()

        ZStack(alignment: .bottom) {
            Theme.background.ignoresSafeArea()

            ScrollViewReader { scroller in
                VStack(spacing: 0) {
                    header(scroller: scroller)

                    GeometryReader { proxy in
                        let drop = Self.overviewDrop(available: proxy.size.height)
                        ZStack(alignment: .top) {
                            GreetingReveal(
                                pull: pull, isOverview: isOverview, drop: drop,
                                content: HomeGreeting(
                                    summary: summary,
                                    name: profiles.first?.displayName ?? "",
                                    facts: overviewFacts(attention, summary: summary)
                                )
                                // Stops short of the lowered card's grabber.
                                .frame(height: max(0, drop - 28), alignment: .top)
                            )
                            LoweredCard(
                                pull: pull, isOverview: isOverview, drop: drop,
                                content: card(
                                    summary: summary, attention: attention,
                                    dayEntries: dayEntries, selection: $app.selectedDay
                                )
                            )
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                    }
                }
            }
            .frame(maxWidth: Theme.contentMaxWidth)
            .frame(maxWidth: .infinity)

            // A soft fade so entries scrolling underneath the buttons stay readable.
            LinearGradient(
                colors: [Theme.background.opacity(0), Theme.background.opacity(0.92)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
            .frame(height: 120)
            .allowsHitTesting(false)

            FloatingBar(showsMenu: isCompact, isClustered: isOverview)
                .frame(maxWidth: Theme.contentMaxWidth)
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
        .floatingCard(item: $actionEntry) { entry in
            EntryActionCard(
                entry: entry,
                onConfirm: entry.isEstimate ? {
                    actionEntry = nil
                    app.sheet = .confirm(entry)
                } : nil,
                onEdit: entry.kind == .expense || entry.kind == .income ? {
                    actionEntry = nil
                    app.edit(entry)
                } : nil,
                onRemove: {
                    actionEntry = nil
                    withAnimation { store.deleteEntry(entry) }
                }
            )
        }
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
    }

    // MARK: Overview

    /// How far the card drops: far enough to leave the week strip and the
    /// top of the list showing above the buttons.
    private static func overviewDrop(available: CGFloat) -> CGFloat {
        min(max(available - 240, 120), 480)
    }

    private func setOverview(_ shown: Bool, scroller: ScrollViewProxy? = nil) {
        if shown { scroller?.scrollTo(Self.topID, anchor: .top) }
        withAnimation(Self.overviewSpring) {
            isOverview = shown
            pull.released = shown ? pull.overscroll : 0
            pull.lift = 0
        }
    }

    /// Dragging the lowered card: up past a short distance raises it again.
    private var liftGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { value in
                pull.lift = -value.translation.height
            }
            .onEnded { value in
                let lifted = -value.translation.height
                let flung = -value.predictedEndTranslation.height
                if lifted > 60 || flung > 220 {
                    setOverview(false)
                } else {
                    withAnimation(.snappy) { pull.lift = 0 }
                }
            }
    }

    // MARK: Card

    /// The week strip and the list. Normally it fills the screen under the
    /// header with no visible edge; lowered, it shows as a card with a grabber.
    private func card(
        summary: BudgetSummary, attention: HomeAttention,
        dayEntries: [LedgerEntry], selection: Binding<DayKey>
    ) -> some View {
        VStack(spacing: 0) {
            PullFollowing(
                pull: pull,
                content: WeekStrip(selection: selection, today: today.key)
                    .padding(.top, Theme.Space.s)
            )
            .zIndex(1)

            list(summary: summary, attention: attention, dayEntries: dayEntries)
        }
        .background(alignment: .top) {
            cardChrome
                .opacity(isOverview ? 1 : 0)
                .allowsHitTesting(isOverview)
        }
    }

    private var cardChrome: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: Theme.Radius.floatingCard, topTrailingRadius: Theme.Radius.floatingCard,
            style: .continuous
        )
        return ZStack(alignment: .top) {
            shape.fill(Theme.surface.opacity(0.55))
            shape.strokeBorder(Theme.separator, lineWidth: 1)
            Capsule()
                .fill(Theme.textTertiary.opacity(0.6))
                .frame(width: 36, height: 5)
                .padding(.top, 9)
        }
        .padding(.horizontal, Theme.Space.s)
        // Room above the week strip for the grabber.
        .padding(.top, -16)
        .contentShape(Rectangle())
        .onTapGesture { setOverview(false) }
        .gesture(liftGesture)
        .accessibilityHidden(true)
    }

    private func list(summary: BudgetSummary, attention: HomeAttention, dayEntries: [LedgerEntry]) -> some View {
        List {
            Group {
                HeroView(summary: summary) { app.showsBreakdown = true }
                    .padding(.horizontal, Theme.Space.xl)
                    .padding(.top, Theme.Space.l)
                    .id(Self.topID)
                attentionRows(summary: summary, attention: attention)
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
                        .overlay(alignment: .bottom) {
                            if entry.id != dayEntries.last?.id { DottedDivider() }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { actionEntry = entry }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                withAnimation { store.deleteEntry(entry) }
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .contextMenu {
                            if entry.isEstimate {
                                Button("Confirm amount", systemImage: "checkmark.circle") {
                                    app.sheet = .confirm(entry)
                                }
                            }
                            if entry.kind == .expense || entry.kind == .income {
                                Button("Edit", systemImage: "pencil") { app.edit(entry) }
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

            // Room to scroll the last row clear of the floating buttons.
            Color.clear
                .frame(height: 96)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .accessibilityHidden(true)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        // `.never` rather than `.hidden`: a Mac with a mouse attached shows
        // hidden indicators anyway.
        .scrollIndicators(.never)
        .scrollDisabled(isOverview)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            max(0, -(geometry.contentOffset.y + geometry.contentInsets.top))
        } action: { _, pulled in
            pull.overscroll = pulled
        }
        .onScrollPhaseChange { oldPhase, newPhase, context in
            // Letting go of a pull past the threshold lowers the card.
            guard oldPhase == .interacting, newPhase != .interacting, !isOverview else { return }
            let pulled = -(context.geometry.contentOffset.y + context.geometry.contentInsets.top)
            if pulled > Self.pullThreshold { setOverview(true) }
        }
        .overlay(alignment: .top) {
            // Rows fade out as they pass under the week strip.
            LinearGradient(
                colors: [Theme.background, Theme.background.opacity(0)],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: 14)
            .opacity(isOverview ? 0 : 1)
            .allowsHitTesting(false)
        }
        .overlay {
            if isOverview {
                // While lowered, the list itself is a handle: tap or drag up to raise it.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { setOverview(false) }
                    .gesture(liftGesture)
                    .accessibilityHidden(true)
            }
        }
    }

    // MARK: Header

    private func header(scroller: ScrollViewProxy) -> some View {
        let day = app.selectedDay
        let isToday = day == today.key
        return HStack(alignment: .center) {
            Button {
                // On another day the number is the way back to today; on
                // today it shows or hides the overview.
                if isToday {
                    setOverview(!isOverview, scroller: scroller)
                } else {
                    withAnimation(.snappy) { app.selectedDay = today.key }
                }
            } label: {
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
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isToday ? "Today, \(day.monthAndDay)" : day.monthAndDay)
            .accessibilityHint(!isToday ? "Goes back to today" : isOverview ? "Shows the list" : "Shows the summary")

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

    /// What needs attention today, worked out once per pass and shared by the
    /// rows in the list and the facts in the overview.
    private struct HomeAttention {
        var dueCards: [(card: CreditCard, status: CardStatus)]
        var activeTrip: Trip?
        var tripTotal: Int
        var pending: [LedgerEntry]
    }

    private func attention() -> HomeAttention {
        let dueCards = cards
            .map { (card: $0, status: Calc.cardStatus($0, entries: entries, today: today.key)) }
            .filter { $0.status.remainingToPay > 0 && $0.status.daysUntilDue <= 7 }
        let activeTrip = trips.filter { $0.covers(today.key) }.max { $0.startDayKey < $1.startDayKey }
        return HomeAttention(
            dueCards: dueCards,
            activeTrip: activeTrip,
            tripTotal: activeTrip.map { Calc.tripSummary($0, entries: entries).total } ?? 0,
            pending: entries.filter { $0.isEstimate && $0.dayKey <= today.key.value }
        )
    }

    private func overviewFacts(_ attention: HomeAttention, summary: BudgetSummary) -> OverviewFacts {
        let soonest = attention.dueCards.min { $0.status.daysUntilDue < $1.status.daysUntilDue }
        return OverviewFacts(
            pendingCount: attention.pending.count,
            cardDue: soonest.map {
                OverviewFacts.CardDue(
                    name: $0.card.name,
                    amount: $0.status.remainingToPay,
                    due: $0.status.dueDate.distanceLabel(from: today.key),
                    isOverdue: $0.status.daysUntilDue < 0
                )
            },
            trip: attention.activeTrip.map {
                OverviewFacts.TripFact(
                    name: $0.emoji.isEmpty ? $0.name : "\($0.emoji) \($0.name)",
                    day: DayKey($0.startDayKey).days(until: today.key) + 1,
                    total: attention.tripTotal
                )
            },
            nextBill: upcoming(.expense),
            nextIncome: upcoming(.income),
            topCategory: topCategory(summary)
        )
    }

    /// The recurring item of one kind that posts soonest after today.
    private func upcoming(_ kind: EntryKind) -> OverviewFacts.Upcoming? {
        let tomorrow = today.key.adding(days: 1)
        return rules
            .filter { $0.kind == kind && !$0.isPaused }
            .compactMap { rule in rule.recurrence.next(onOrAfter: tomorrow).map { (rule: rule, day: $0) } }
            .min { $0.day < $1.day }
            .map {
                OverviewFacts.Upcoming(
                    title: $0.rule.title, amount: $0.rule.amountMinor,
                    date: $0.day.shortDate, isEstimate: $0.rule.isVariable
                )
            }
    }

    /// The category with the most spent on it this cycle, if it has a name.
    private func topCategory(_ summary: BudgetSummary) -> OverviewFacts.TopCategory? {
        guard let top = summary.spendByCategory.max(by: { $0.value < $1.value }),
              top.value > 0, let id = top.key,
              let name = entries.lazy.compactMap(\.category).first(where: { $0.id == id })?.name
        else { return nil }
        return OverviewFacts.TopCategory(name: name, amount: top.value)
    }

    @ViewBuilder
    private func attentionRows(summary: BudgetSummary, attention: HomeAttention) -> some View {
        let dueCards = attention.dueCards
        let activeTrip = attention.activeTrip
        let hasPeople = summary.owedToMe > 0 || summary.iOwe > 0
        let pending = attention.pending

        if !dueCards.isEmpty || activeTrip != nil || hasPeople || !pending.isEmpty {
            VStack(spacing: Theme.Space.s) {
                if pending.count == 1, let entry = pending.first {
                    AttentionRow(
                        symbol: "questionmark.circle.fill",
                        tint: Theme.warning,
                        title: "\(entry.title.isEmpty ? "Amount" : entry.title) · ≈ \(money(entry.amountMinor, currency))",
                        detail: entry.kind == .income ? "Tap to enter what really landed" : "Tap to enter what was really charged"
                    ) {
                        app.sheet = .confirm(entry)
                    }
                } else if pending.count > 1 {
                    AttentionRow(
                        symbol: "questionmark.circle.fill",
                        tint: Theme.warning,
                        title: "\(pending.count) amounts to confirm",
                        detail: "Added as estimates. Tap to enter the real figures"
                    ) {
                        app.sheet = .pending
                    }
                }
                if let trip = activeTrip {
                    let tripTotal = attention.tripTotal
                    AttentionRow(
                        symbol: "airplane",
                        tint: Color(hex: "3E9BFF"),
                        title: trip.emoji.isEmpty ? trip.name : "\(trip.emoji) \(trip.name)",
                        detail: "Day \(DayKey(trip.startDayKey).days(until: today.key) + 1) · \(money(tripTotal, currency)) so far"
                    ) {
                        app.open(.trips, compact: isCompact)
                    }
                }
                ForEach(dueCards, id: \.card.id) { card, status in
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
        let subtitle = entry.detailLine(showsDay: showsDay)

        HStack(spacing: Theme.Space.m) {
            IconBadge(symbol: symbol, color: tint, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.displayTitle)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                if entry.isEstimate {
                    Text("\(Text("To confirm").foregroundStyle(Theme.warning))\(subtitle.isEmpty ? "" : " · \(subtitle)")")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                } else if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: Theme.Space.s)
            VStack(alignment: .trailing, spacing: 2) {
                Text(entry.amountLabel(currency: currency))
                    .font(.body.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(entry.amountTint)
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
        case .forex: "banknote.fill"
        }
    }

    private var tint: Color {
        switch entry.kind {
        case .expense, .income: entry.category?.color ?? Theme.textSecondary
        case .cardPayment: entry.card.map { Color(hex: $0.colorHex) } ?? Theme.textSecondary
        case .settlement: entry.direction == .inflow ? Theme.positive : Theme.textSecondary
        case .adjustment: Theme.textSecondary
        case .forex: Color(hex: "3E9BFF")
        }
    }

    /// For a split expense: the full bill, shown under the user's share.
    private var secondaryAmount: String? {
        guard entry.kind == .expense, entry.snapshot.myShare != entry.amountMinor else { return nil }
        return "of \(money(entry.amountMinor, currency))"
    }
}

/// How an entry reads in a list or a card.
extension LedgerEntry {
    /// The entry's own title, or a name for what it is.
    var displayTitle: String {
        if !title.isEmpty { return title }
        switch kind {
        case .expense: return category?.name ?? "Expense"
        case .income: return category?.name ?? "Income"
        case .cardPayment: return "Card payment"
        case .settlement: return "Settlement"
        case .adjustment: return "Balance correction"
        case .forex: return direction == .inflow ? "Converted forex back" : "Bought forex"
        }
    }

    /// The amount in the currency it was made in, e.g. "$30".
    private var foreignText: String? {
        guard let amount = foreignAmountMinor, let code = foreignCurrencyCode else { return nil }
        return Money.format(minor: amount, currencyCode: code)
    }

    /// The small print under the title: "$30 · Forex · NYC".
    func detailLine(showsDay: Bool) -> String {
        var parts: [String] = []
        if showsDay { parts.append(day.shortDate) }
        switch kind {
        case .expense:
            if let foreignText { parts.append(foreignText) }
            if !title.isEmpty, let category, category.name != title {
                parts.append(category.name)
            }
            if fromForex {
                parts.append("Forex")
            } else if let payer = paidBy {
                parts.append("\(payer.name) paid")
            } else if let card {
                parts.append(card.name)
            }
            let others = liveShares.filter { !$0.isMine }.count
            if others > 0 { parts.append("Split with \(others)") }
            if let trip { parts.append(trip.emoji.isEmpty ? trip.name : "\(trip.emoji) \(trip.name)") }
            if recurringRule != nil { parts.append("Recurring") }
        case .income:
            if !title.isEmpty, let category, category.name != title {
                parts.append(category.name)
            }
            if recurringRule != nil { parts.append("Recurring") }
        case .cardPayment:
            parts.append("From bank")
        case .settlement:
            if let trip { parts.append(trip.name) }
        case .adjustment:
            break
        case .forex:
            if let foreignText { parts.append(foreignText) }
            if let trip { parts.append(trip.name) }
        }
        return parts.joined(separator: " · ")
    }

    /// The amount as shown on the right of a row: the user's share of an
    /// expense, signed for money coming in, "≈" for an estimate.
    func amountLabel(currency: String) -> String {
        let approx = isEstimate ? "≈ " : ""
        let full = Money.format(minor: amountMinor, currencyCode: currency)
        switch kind {
        case .expense:
            return approx + Money.format(minor: snapshot.myShare, currencyCode: currency)
        case .income:
            return "\(approx)+\(full)"
        case .cardPayment:
            return full
        case .settlement, .adjustment:
            return direction == .inflow ? "+\(full)" : "−\(full)"
        case .forex:
            return direction == .inflow ? "+\(full)" : full
        }
    }

    var amountTint: Color {
        switch kind {
        case .income: Theme.positive
        case .settlement, .adjustment, .forex: direction == .inflow ? Theme.positive : Theme.textPrimary
        case .cardPayment: Theme.textSecondary
        case .expense: Theme.textPrimary
        }
    }
}

// MARK: - Floating bar

/// The three floating buttons at the bottom of Home.
struct FloatingBar: View {
    /// The menu button is only needed where there is no sidebar.
    let showsMenu: Bool
    /// Draws the side buttons in beside the plus button (Home's overview).
    var isClustered = false

    @Environment(AppModel.self) private var app
    @Environment(Today.self) private var today

    var body: some View {
        let isToday = app.selectedDay == today.key
        GlassEffectContainer {
            HStack(spacing: 0) {
                if showsMenu {
                    CircleButton(symbol: "circle.grid.2x2.fill", label: "Menu") {
                        app.openHub()
                    }
                } else {
                    Color.clear.frame(width: 52, height: 52)
                }

                gap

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

                gap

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
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, Theme.Space.xl)
        .padding(.top, Theme.Space.s)
        .padding(.bottom, Theme.Space.s)
        .animation(.spring(duration: 0.5, bounce: 0.18), value: isClustered)
    }

    /// Stretches to push the side buttons to the edges, or closes to a sliver.
    private var gap: some View {
        Spacer(minLength: Theme.Space.s)
            .frame(maxWidth: isClustered ? Theme.Space.s : .infinity)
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
        var text = "\(cycle.start.shortDate) – \(cycle.end.shortDate) · spent \(money(summary.spentThisCycle, currency)) so far"
        if summary.forexHeld > 0 {
            text += ". Forex you hold (cost \(money(summary.forexHeld, currency))) is kept apart and isn't counted here."
        }
        return text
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

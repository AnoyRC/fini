import FiniCore
import SwiftUI

// The pieces of Home's pull-down overview. Each small wrapper reads `HomePull`
// itself, so a pull or a drag redraws only that wrapper and not the screen.

/// Moves its content down with the list while the list is pulled past its top,
/// so the week strip travels with the rows instead of staying behind.
struct PullFollowing<Content: View>: View {
    let pull: HomePull
    let content: Content

    var body: some View {
        content.offset(y: pull.overscroll)
    }
}

/// Lowers its content by `drop` in the overview, less however far it has been
/// dragged back up.
struct LoweredCard<Content: View>: View {
    let pull: HomePull
    let isOverview: Bool
    let drop: CGFloat
    let content: Content

    var body: some View {
        content
            // After a pull is let go the list springs back to its own top.
            // This cancels that, so the card only ever moves down from where
            // the finger left it.
            .offset(y: isOverview ? pull.released - pull.overscroll : 0)
            .offset(y: resting)
    }

    private var resting: CGFloat {
        guard isOverview else { return 0 }
        let lowered = drop - pull.released
        let lift = pull.lift
        // Dragging further down gives a little and no more.
        return lift < 0 ? lowered + min(-lift / 4, 40) : max(-pull.released, lowered - lift)
    }
}

/// Shows its content only in the overview: it comes into focus as the card
/// drops, and fades again as the card is dragged back up.
struct GreetingReveal<Content: View>: View {
    let pull: HomePull
    let isOverview: Bool
    let drop: CGFloat
    let content: Content

    var body: some View {
        content
            .opacity(progress)
            .blur(radius: (1 - progress) * 10)
            .allowsHitTesting(false)
            .accessibilityHidden(!isOverview)
    }

    private var progress: Double {
        guard isOverview, drop > 0 else { return 0 }
        return Double(max(0, min(1, 1 - pull.lift / drop)))
    }
}

/// What the overview can say that the budget summary alone doesn't hold.
struct OverviewFacts {
    struct CardDue {
        var name: String
        var amount: Int
        /// "in 5 days", "tomorrow", "today".
        var due: String
        var isOverdue: Bool
    }

    struct TripFact {
        var name: String
        var day: Int
        var total: Int
    }

    /// The next time a recurring bill or income posts.
    struct Upcoming {
        var title: String
        var amount: Int
        /// "5 Dec"
        var date: String
        /// The amount changes each time, so this one is a guess.
        var isEstimate: Bool
    }

    struct TopCategory {
        var name: String
        var amount: Int
    }

    /// Estimates still waiting for their real amount.
    var pendingCount = 0
    /// The card bill due soonest, if one is due within the week.
    var cardDue: CardDue?
    /// The trip under way today.
    var trip: TripFact?
    var nextBill: Upcoming?
    var nextIncome: Upcoming?
    /// Where most of this month's spending went.
    var topCategory: TopCategory?
}

/// What sits behind the lowered list: a greeting, the headline in words, and
/// as many plain facts about the month as the space holds.
struct HomeGreeting: View {
    let summary: BudgetSummary
    /// The name from Settings; left out of the greeting when empty.
    let name: String
    var facts = OverviewFacts()

    @Environment(\.currencyCode) private var currency

    private struct Fact: Identifiable {
        let id: String
        let symbol: String
        let text: Text

        init(_ id: String, _ symbol: String, _ text: Text) {
            self.id = id
            self.symbol = symbol
            self.text = text
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(salutation)
                    .foregroundStyle(Theme.textPrimary)
                sentence
                    .foregroundStyle(Theme.textTertiary)
            }
            .font(.title3.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)

            FittingStack(spacing: 11) {
                ForEach(rows) { fact in
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.m) {
                        Image(systemName: fact.symbol)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.textTertiary)
                            .frame(width: 20)
                        fact.text
                            .font(.callout.weight(.medium))
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(.top, Theme.Space.xl)
            .frame(maxHeight: .infinity, alignment: .top)
            .clipped()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.Space.xl)
        .padding(.top, Theme.Space.l)
        .accessibilityElement(children: .combine)
    }

    private var salutation: String {
        let hour = Calendar.current.component(.hour, from: .now)
        let greeting = switch hour {
        case 5..<12: "Good morning"
        case 12..<17: "Good afternoon"
        default: "Good evening"
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "\(greeting)," : "\(greeting), \(trimmed)."
    }

    /// The same figure as the headline, said the way the hero says it.
    private var sentence: Text {
        if summary.left < 0 {
            let over = Text(money(-summary.left, currency)).foregroundStyle(Theme.accent)
            return Text("You're over by \(over) this month.")
        }
        return Text("You have \(amount(summary.left)) left this month.")
    }

    // MARK: Facts

    private func strong(_ string: String) -> Text {
        Text(string).foregroundStyle(Theme.textPrimary)
    }

    private func amount(_ minor: Int) -> Text {
        strong(money(minor, currency))
    }

    /// Most useful first; ones with nothing to say are left out. Every figure
    /// is one the app already shows somewhere else.
    private var rows: [Fact] {
        let s = summary
        var rows: [Fact] = []

        if s.left >= 0 {
            // Whole units, as in the hero: nobody budgets a day to the paisa.
            let scale = Money.scale(for: currency)
            let days = s.daysRemaining == 1 ? "1 day" : "\(s.daysRemaining) days"
            rows.append(Fact(
                "allowance", "calendar",
                Text("That's \(amount(s.dailyAllowance / scale * scale)) a day, with \(strong(days)) left.")
            ))
        }

        rows.append(Fact(
            "today", "bag",
            s.spentToday > 0
                ? Text("You've spent \(amount(s.spentToday)) today.")
                : Text("Nothing spent today so far.")
        ))
        if s.spentThisCycle > 0, s.spentThisCycle != s.spentToday {
            rows.append(Fact("month", "chart.pie", Text("\(amount(s.spentThisCycle)) spent so far this month.")))
        }

        rows.append(Fact(
            "bank", "building.columns",
            s.bankBalance < 0
                ? Text("Your bank is overdrawn by \(amount(-s.bankBalance)).")
                : Text("\(amount(s.bankBalance)) is in your bank.")
        ))

        if s.incomeExpected > 0, s.billsAhead > 0 {
            rows.append(Fact(
                "ahead", "arrow.up.arrow.down",
                Text("Still to come: \(amount(s.incomeExpected)) in, \(amount(s.billsAhead)) in bills.")
            ))
        } else if s.incomeExpected > 0 {
            rows.append(Fact("ahead", "arrow.down.left", Text("\(amount(s.incomeExpected)) of income is still to come.")))
        } else if s.billsAhead > 0 {
            rows.append(Fact("ahead", "arrow.up.right", Text("\(amount(s.billsAhead)) in bills is still to come.")))
        }

        if let due = facts.cardDue {
            rows.append(Fact(
                "card", "creditcard",
                due.isOverdue
                    ? Text("\(strong(due.name)) is overdue, with \(amount(due.amount)) to pay.")
                    : Text("\(strong(due.name)) needs \(amount(due.amount)), due \(due.due).")
            ))
        } else if s.cardOwed > 0 {
            rows.append(Fact("card", "creditcard", Text("\(amount(s.cardOwed)) is owed on your cards.")))
        }

        if s.owedToMe > 0, s.iOwe > 0 {
            rows.append(Fact("people", "person.2", Text("People owe you \(amount(s.owedToMe)); you owe \(amount(s.iOwe)).")))
        } else if s.owedToMe > 0 {
            rows.append(Fact("people", "person.2", Text("People owe you \(amount(s.owedToMe)).")))
        } else if s.iOwe > 0 {
            rows.append(Fact("people", "person.2", Text("You owe people \(amount(s.iOwe)).")))
        }

        if facts.pendingCount == 1 {
            rows.append(Fact("pending", "questionmark.circle", Text("\(strong("1 amount")) is still an estimate.")))
        } else if facts.pendingCount > 1 {
            rows.append(Fact(
                "pending", "questionmark.circle",
                Text("\(strong("\(facts.pendingCount) amounts")) are still estimates.")
            ))
        }

        if let bill = facts.nextBill {
            rows.append(Fact(
                "bill", "arrow.up.right",
                bill.isEstimate
                    ? Text("\(strong(bill.title)) of about \(amount(bill.amount)) goes out on \(bill.date).")
                    : Text("\(strong(bill.title)) of \(amount(bill.amount)) goes out on \(bill.date).")
            ))
        }
        if let income = facts.nextIncome {
            rows.append(Fact(
                "income", "arrow.down.left",
                income.isEstimate
                    ? Text("\(strong(income.title)) of about \(amount(income.amount)) lands on \(income.date).")
                    : Text("\(strong(income.title)) of \(amount(income.amount)) lands on \(income.date).")
            ))
        }

        if let trip = facts.trip {
            rows.append(Fact(
                "trip", "airplane",
                Text("\(strong(trip.name)) is on day \(trip.day), at \(amount(trip.total)) so far.")
            ))
        }

        if s.forexHeld > 0 {
            rows.append(Fact("forex", "banknote", Text("Forex in hand cost \(amount(s.forexHeld)), kept apart.")))
        }

        if let top = facts.topCategory {
            rows.append(Fact(
                "category", "tag",
                Text("\(strong(top.name)) is your biggest spend this month, at \(amount(top.amount)).")
            ))
        }

        if s.incomeThisCycle > 0 {
            rows.append(Fact("earned", "plus.circle", Text("\(amount(s.incomeThisCycle)) has come in this month.")))
        }

        return rows
    }
}

/// Stacks rows from the top and shows only the ones that fit whole, so a
/// short screen gets fewer rows rather than a cut-off one.
struct FittingStack: Layout {
    var spacing: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        let natural = heights(subviews, width: width).reduce(0, +)
            + spacing * CGFloat(max(0, subviews.count - 1))
        return CGSize(width: width, height: min(natural, proposal.height ?? natural))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        var fits = true
        for (subview, height) in zip(subviews, heights(subviews, width: bounds.width)) {
            fits = fits && y + height <= bounds.maxY + 0.5
            // A layout can't leave a row out, so one that doesn't fit is
            // parked far below, where the caller's clip hides it.
            let origin = CGPoint(x: bounds.minX, y: fits ? y : bounds.maxY + 4000)
            subview.place(at: origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height + spacing
        }
    }

    private func heights(_ subviews: Subviews, width: CGFloat) -> [CGFloat] {
        subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
    }
}

/// The dotted rule between rows of a list.
struct DottedDivider: View {
    var body: some View {
        GeometryReader { proxy in
            Path { path in
                path.move(to: CGPoint(x: 0, y: 0.5))
                path.addLine(to: CGPoint(x: proxy.size.width, y: 0.5))
            }
            .stroke(Theme.textTertiary.opacity(0.45), style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [1, 5]))
        }
        .frame(height: 1)
        .accessibilityHidden(true)
    }
}

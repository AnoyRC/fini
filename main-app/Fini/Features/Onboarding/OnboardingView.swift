import FiniCore
import SwiftData
import SwiftUI

/// First-run setup: an optional account, an optional look at fini Pro, then
/// currency, bank balance, income and regular bills. Every step can be
/// skipped; everything can be changed later.
struct OnboardingView: View {
    let profile: Profile

    @Environment(FiniStore.self) private var store
    @Environment(Today.self) private var today
    @Environment(AccountModel.self) private var account
    @Environment(ProModel.self) private var pro

    @Query(filter: RecurringRule.live, sort: \RecurringRule.createdAt) private var rules: [RecurringRule]

    private enum Step: Int, CaseIterable {
        case welcome, account, pro, currency, balance, income, bills
    }

    /// The account step only appears when this build can actually sign someone
    /// in, and the Pro step only for someone who has, since Pro belongs to an
    /// account.
    private var steps: [Step] {
        Step.allCases.filter { step in
            switch step {
            case .account: account.offersSignIn
            case .pro: pro.isAvailable && account.isSignedIn
            default: true
            }
        }
    }

    private enum SetupPicker: String, Identifiable {
        case frequency, payday
        var id: String { rawValue }
    }

    @State private var step: Step = .welcome
    @State private var currency = "USD"
    @State private var balance = AmountInput(fractionDigits: 2)
    @State private var income = AmountInput(fractionDigits: 2)
    @State private var incomeFrequency: Frequency = .monthly
    @State private var incomeVaries = false
    @State private var payday = DayKey(date: .now)
    @State private var picker: SetupPicker?
    @State private var billForm: RuleFormRequest?
    @State private var didLoad = false

    var body: some View {
        VStack(spacing: 0) {
            topBar

            Group {
                switch step {
                case .welcome: welcome
                case .account: accountStep
                case .pro: proStep
                case .currency: currencyStep
                case .balance: balanceStep
                case .income: incomeStep
                case .bills: billsStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.asymmetric(
                insertion: .move(edge: .trailing).combined(with: .opacity),
                removal: .move(edge: .leading).combined(with: .opacity)
            ))
            .id(step)

            PrimaryButton(title: continueTitle, action: advance)
                .keyboardShortcut(.defaultAction)
                .padding(.horizontal, Theme.Space.xl)
                .padding(.bottom, Theme.Space.l)
        }
        .frame(maxWidth: Theme.contentMaxWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background.ignoresSafeArea())
        .environment(\.currencyCode, currency)
        .floatingCard(item: $picker) { picker in
            switch picker {
            case .frequency:
                VStack(spacing: 0) {
                    FloatingCardTitle(title: "How often are you paid?")
                    VStack(spacing: 2) {
                        ForEach(Frequency.allCases, id: \.self) { option in
                            RadioRow(title: option.label, isSelected: incomeFrequency == option) {
                                incomeFrequency = option
                                self.picker = nil
                            }
                        }
                    }
                    .padding(.horizontal, Theme.Space.s)
                    .padding(.bottom, Theme.Space.l)
                }
            case .payday:
                CalendarCard(selection: $payday, today: today.key) { self.picker = nil }
            }
        }
        .sheet(item: $billForm) { request in
            switch request {
            case .new(let kind): RuleFormSheet(rule: nil, kind: kind)
            case .edit(let rule): RuleFormSheet(rule: rule, kind: rule.kind)
            }
        }
        .onAppear(perform: load)
    }

    // MARK: Chrome

    private var topBar: some View {
        HStack {
            if step != .welcome {
                Button {
                    move(by: -1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 40, height: 40)
                        .background(Theme.surface, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back")
            }
            Spacer()
            HStack(spacing: 6) {
                ForEach(steps, id: \.self) { item in
                    Capsule()
                        .fill(item == step ? Theme.textPrimary : Theme.textTertiary)
                        .frame(width: item == step ? 18 : 6, height: 6)
                }
            }
            .accessibilityHidden(true)
            Spacer()
            Button("Skip", action: finish)
                .buttonStyle(.plain)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.textSecondary)
                .frame(minWidth: 40, minHeight: 40)
        }
        .padding(.horizontal, Theme.Space.l)
        .padding(.top, Theme.Space.s)
        .animation(.snappy, value: step)
    }

    private var continueTitle: String {
        switch step {
        case .welcome: "Get started"
        case .account: account.isSignedIn ? "Continue" : "Continue without an account"
        case .pro: pro.isPro ? "Continue" : "Not now"
        case .bills: "Finish"
        case .income: income.minor > 0 ? "Continue" : "Skip for now"
        default: "Continue"
        }
    }

    private func heading(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text(title)
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(subtitle)
                .font(.body)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.Space.xl)
        .padding(.top, Theme.Space.xl)
    }

    // MARK: Steps

    private var welcome: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            Spacer()
            HStack(spacing: 10) {
                Text("fini")
                    .font(.display(64, weight: .heavy))
                    .foregroundStyle(Theme.textPrimary)
                Circle().fill(Theme.accent).frame(width: 18, height: 18)
            }
            Text("Tell it what's in your bank, what you earn and what you owe each month. After that, just log what you spend. fini keeps track of what's left.")
                .font(.title3)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Spacer()
        }
        .padding(.horizontal, Theme.Space.xl)
    }

    private var accountStep: some View {
        VStack(spacing: 0) {
            heading(
                "Want an account?",
                "It's optional. fini works fully on this device without one, online or off. Signing in gets you ready for fini Pro, which backs up your data and keeps your devices in step."
            )
            Spacer()
            Group {
                if let user = account.user {
                    VStack(spacing: Theme.Space.s) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(Theme.positive)
                        Text("You're signed in")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                        if let line = user.email ?? (user.displayName.isEmpty ? nil : user.displayName) {
                            Text(line)
                                .font(.subheadline)
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                } else {
                    SignInPanel(onSignedIn: signedIn)
                }
            }
            .padding(.horizontal, Theme.Space.xl)
            Spacer()
            Spacer()
        }
    }

    private var proStep: some View {
        VStack(spacing: 0) {
            heading(
                "fini Pro",
                "fini Pro backs up your data and keeps your iPhone, iPad and Mac in step. Everything else in fini is free, with or without it."
            )
            Spacer()
            ProSetupStep()
                .padding(.horizontal, Theme.Space.xl)
            Spacer()
            Spacer()
        }
    }

    private var currencyStep: some View {
        VStack(spacing: Theme.Space.l) {
            heading("Which currency do you use?", "Every amount in fini uses this one currency.")
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(currencyChoices, id: \.self) { code in
                        RadioRow(
                            title: Locale.current.localizedString(forCurrencyCode: code) ?? code,
                            subtitle: "\(code) · \(Money.symbol(for: code))",
                            isSelected: currency == code
                        ) {
                            currency = code
                        }
                    }
                }
                .padding(.horizontal, Theme.Space.s)
            }
        }
    }

    private var balanceStep: some View {
        VStack(spacing: 0) {
            heading("How much is in your bank right now?", "This is where fini starts counting from.")
            Spacer()
            AmountInputText(input: balance, size: 56)
                .padding(.horizontal, Theme.Space.xl)
            Spacer()
            Keypad(input: $balance)
                .padding(.horizontal, Theme.Space.l)
                .padding(.bottom, Theme.Space.l)
        }
    }

    private var incomeStep: some View {
        VStack(spacing: 0) {
            heading("What do you earn?", "fini adds it to your balance on payday, every time.")
            Spacer()
            AmountInputText(input: income, size: 56)
                .padding(.horizontal, Theme.Space.xl)
            HStack(spacing: Theme.Space.s) {
                Chip(symbol: "repeat", title: incomeFrequency.label, isActive: true) { picker = .frequency }
                Chip(symbol: "calendar", title: "Next on \(payday.shortDate)", isActive: true) { picker = .payday }
            }
            .padding(.top, Theme.Space.l)
            Chip(
                symbol: "arrow.up.arrow.down",
                title: incomeVaries ? "Changes each time" : "Same each time",
                isActive: incomeVaries
            ) {
                withAnimation(.snappy) { incomeVaries.toggle() }
            }
            .padding(.top, Theme.Space.s)
            if incomeVaries {
                Text("fini adds this as an estimate on payday and asks you what really landed.")
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Theme.Space.xl)
                    .padding(.top, Theme.Space.s)
                    .transition(.opacity)
            }
            Spacer()
            Keypad(input: $income)
                .padding(.horizontal, Theme.Space.l)
                .padding(.bottom, Theme.Space.l)
        }
    }

    private var billsStep: some View {
        let bills = rules.filter { $0.kind == .expense }
        return VStack(spacing: Theme.Space.l) {
            heading("Any regular bills?", "Rent, subscriptions, loan payments. fini logs each one on its day.")
            ScrollView {
                VStack(spacing: Theme.Space.m) {
                    if !bills.isEmpty {
                        Panel {
                            ForEach(bills) { rule in
                                Button {
                                    billForm = .edit(rule)
                                } label: {
                                    RuleRow(rule: rule, today: today.key)
                                }
                                .buttonStyle(.plain)
                                if rule.id != bills.last?.id { RowDivider() }
                            }
                        }
                    }
                    Button {
                        billForm = .new(.expense)
                    } label: {
                        HStack(spacing: Theme.Space.s) {
                            Image(systemName: "plus")
                            Text(bills.isEmpty ? "Add a bill" : "Add another")
                        }
                        .font(.body.weight(.medium))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 54)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, Theme.Space.l)
            }
        }
    }

    // MARK: Logic

    /// The device's currency first, then a short list of common ones.
    private var currencyChoices: [String] {
        var codes = [profile.currencyCode]
        for code in ["INR", "USD", "EUR", "GBP", "AED", "SGD", "AUD", "CAD", "JPY", "CHF", "CNY", "BRL", "ZAR"]
        where !codes.contains(code) {
            codes.append(code)
        }
        return codes
    }

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        currency = profile.currencyCode
        resetInputs()
        payday = today.key.startOfMonth.adding(months: 1)
    }

    private func resetInputs() {
        let digits = Money.fractionDigits(for: currency)
        if balance.fractionDigits != digits { balance = AmountInput(fractionDigits: digits) }
        if income.fractionDigits != digits { income = AmountInput(fractionDigits: digits) }
    }

    private func advance() {
        switch step {
        case .currency:
            // Saved now so the bill form on a later step shows the right symbol.
            store.updateProfile(profile) { $0.currencyCode = currency }
            resetInputs()
        case .bills:
            finish()
            return
        default:
            break
        }
        move(by: 1)
    }

    private func move(by offset: Int) {
        let order = steps
        let index = order.firstIndex(of: step) ?? 0
        let target = min(max(index + offset, 0), order.count - 1)
        withAnimation(.snappy) { step = order[target] }
    }

    /// Carries the account's name into the profile when none is set, then moves on.
    private func signedIn() {
        if let name = account.user?.displayName, !name.isEmpty, profile.displayName.isEmpty {
            store.updateProfile(profile) { $0.displayName = name }
        }
        move(by: 1)
    }

    private func finish() {
        store.updateProfile(profile) {
            $0.currencyCode = currency
            $0.openingBalanceMinor = balance.minor
            $0.openingDayKey = today.key.value
            $0.onboardingDone = true
        }
        if income.minor > 0 {
            let salary = store.liveCategories(kind: .income).first { $0.name == "Salary" }
            store.addRule(
                title: "Salary", kind: .income, amountMinor: income.minor,
                frequency: incomeFrequency, start: max(payday, today.key), category: salary,
                isVariable: incomeVaries
            )
        }
        RecurringPoster(store: store).run(today: today.key)
        NotificationScheduler.shared.refresh(store: store, today: today.key)
    }
}

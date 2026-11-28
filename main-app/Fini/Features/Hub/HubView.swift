import FiniCore
import SwiftData
import SwiftUI

/// The menu sheet on iPhone: every section of the app, one tap from Home.
struct HubView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app

        NavigationStack(path: $app.hubPath) {
            HubMenu()
                .navigationDestination(for: AppSection.self) { section in
                    SectionScreen(section: section)
                }
        }
        .presentationBackground(Theme.background)
        .presentationCornerRadius(Theme.Radius.floatingCard)
        .presentationDragIndicator(.visible)
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 660)
        #endif
    }
}

private struct HubMenu: View {
    @Environment(Today.self) private var today
    @Environment(\.currencyCode) private var currency
    @Environment(\.dismiss) private var dismiss

    @Query(filter: Profile.live) private var profiles: [Profile]
    @Query(filter: LedgerEntry.live) private var entries: [LedgerEntry]
    @Query(filter: RecurringRule.live) private var rules: [RecurringRule]
    @Query(filter: CreditCard.live) private var cards: [CreditCard]
    @Query(filter: Persona.live) private var personas: [Persona]
    @Query(filter: Trip.live) private var trips: [Trip]

    var body: some View {
        let summary = Calc.budget(
            profile: profiles.first, entries: entries, rules: rules, cards: cards,
            personas: personas, today: today.key
        )

        ScreenScroll {
            ProBanner()

            Panel {
                link(.cards, detail: cardsDetail(summary))
                RowDivider()
                link(.people, detail: peopleDetail(summary))
                RowDivider()
                link(.trips, detail: tripsDetail)
                RowDivider()
                link(.recurring, detail: rules.isEmpty ? "Salary, rent, subscriptions" : "\(rules.count) set up")
                RowDivider()
                link(.breakdown, detail: "\(money(summary.spentThisCycle, currency)) spent this month")
            }

            Panel {
                link(.settings, detail: nil)
            }
        }
        .navigationTitle(greeting)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
        #endif
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
    }

    private var greeting: String {
        let name = profiles.first?.displayName.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty ? "fini" : "Hi, \(name)"
    }

    private func link(_ section: AppSection, detail: String?) -> some View {
        NavigationLink(value: section) {
            ListRow(symbol: section.symbol, title: section.title, subtitle: detail) {
                Chevron()
            }
        }
        .buttonStyle(.plain)
    }

    private func cardsDetail(_ summary: BudgetSummary) -> String {
        if cards.isEmpty { return "Track what you owe and when it's due" }
        let count = cards.count == 1 ? "1 card" : "\(cards.count) cards"
        return "\(count) · \(money(summary.cardOwed, currency)) owed"
    }

    private func peopleDetail(_ summary: BudgetSummary) -> String {
        if personas.isEmpty { return "Split costs and see who owes whom" }
        if summary.owedToMe == 0, summary.iOwe == 0 { return "All settled" }
        var parts: [String] = []
        if summary.owedToMe > 0 { parts.append("Owed \(money(summary.owedToMe, currency))") }
        if summary.iOwe > 0 { parts.append("You owe \(money(summary.iOwe, currency))") }
        return parts.joined(separator: " · ")
    }

    private var tripsDetail: String {
        if let active = trips.filter({ $0.covers(today.key) }).max(by: { $0.startDayKey < $1.startDayKey }) {
            return "\(active.name) is on"
        }
        return trips.isEmpty ? "Track what a trip or event costs" : "\(trips.count) so far"
    }
}

/// The paid plan, not yet available. It only explains what's coming.
struct ProBanner: View {
    @State private var showsInfo = false

    var body: some View {
        Button {
            showsInfo = true
        } label: {
            HStack(spacing: Theme.Space.m) {
                Image(systemName: "icloud.fill")
                    .font(.title2)
                    .foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("fini Pro")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text("Soon")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.white.opacity(0.22), in: Capsule())
                    }
                    Text("Back up and sync across your devices")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.85))
                }
                Spacer(minLength: 0)
            }
            .padding(Theme.Space.l)
            .background(
                LinearGradient(
                    colors: [Color(hex: "E5484D"), Color(hex: "FF8A3D")],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        }
        .buttonStyle(.plain)
        .alert("fini Pro is on its way", isPresented: $showsInfo) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Pro will back up your data and keep it in step across your iPhone, iPad and Mac. Until then, everything stays on this device and fini is free to use.")
        }
    }
}

/// Preferences: profile, money settings, reminders and appearance.
struct SettingsView: View {
    @Environment(FiniStore.self) private var store
    @Environment(Today.self) private var today
    @Environment(AppModel.self) private var app
    @Environment(\.currencyCode) private var currency

    @Query(filter: Profile.live) private var profiles: [Profile]
    @Query(filter: LedgerEntry.live) private var entries: [LedgerEntry]

    @AppStorage("appearance") private var appearance = Appearance.dark.rawValue
    @AppStorage(NotificationScheduler.Keys.cardAlerts) private var cardAlerts = true
    @AppStorage(NotificationScheduler.Keys.dailyReminder) private var dailyReminder = false
    @AppStorage(NotificationScheduler.Keys.dailyReminderMinutes) private var reminderMinutes = 21 * 60

    @State private var showsBalance = false
    @State private var confirmsErase = false
    @State private var notificationsDenied = false

    var body: some View {
        ScreenScroll {
            ProBanner()

            if let profile = profiles.first {
                SectionLabel(text: "You").padding(.top, Theme.Space.s)
                Panel {
                    FieldRow(title: "Name") {
                        TextField("Your name", text: Binding(
                            get: { profile.displayName },
                            set: { newValue in store.updateProfile(profile) { $0.displayName = newValue } }
                        ))
                        .textFieldStyle(.plain)
                        .multilineTextAlignment(.trailing)
                        .font(.body.weight(.medium))
                    }
                    RowDivider()
                    FieldRow(title: "Currency") {
                        Picker("Currency", selection: Binding(
                            get: { profile.currencyCode },
                            set: { newValue in store.updateProfile(profile) { $0.currencyCode = newValue } }
                        )) {
                            ForEach(currencyCodes(including: profile.currencyCode), id: \.self) { code in
                                Text("\(code) · \(Locale.current.localizedString(forCurrencyCode: code) ?? code)").tag(code)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .tint(Theme.textPrimary)
                    }
                }
                Text("Changing currency relabels your amounts. It doesn't convert them.")
                    .font(.footnote)
                    .foregroundStyle(Theme.textTertiary)

                SectionLabel(text: "Money").padding(.top, Theme.Space.s)
                Panel {
                    Button {
                        showsBalance = true
                    } label: {
                        FieldRow(title: "Bank balance") {
                            Text(money(bankBalance(profile), currency))
                                .font(.body.weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(Theme.textPrimary)
                            Chevron()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    RowDivider()
                    DayOfMonthRow(
                        title: "Month starts on the",
                        value: Binding(
                            get: { profile.cycleStartDay },
                            set: { newValue in store.updateProfile(profile) { $0.cycleStartDay = newValue } }
                        ),
                        range: 1...28
                    )
                }
                Text("Set the start day to your payday if you'd rather count from pay to pay.")
                    .font(.footnote)
                    .foregroundStyle(Theme.textTertiary)
            }

            SectionLabel(text: "Reminders").padding(.top, Theme.Space.s)
            Panel {
                ToggleRow(title: "Card bill alerts", isOn: $cardAlerts)
                RowDivider()
                ToggleRow(title: "Daily nudge to log spending", isOn: $dailyReminder)
                if dailyReminder {
                    RowDivider()
                    FieldRow(title: "At") {
                        DatePicker("Time", selection: reminderTime, displayedComponents: .hourAndMinute)
                            .labelsHidden()
                    }
                }
            }
            if notificationsDenied {
                Text("Notifications are turned off for fini in your device's settings, so reminders can't be shown until you allow them there.")
                    .font(.footnote)
                    .foregroundStyle(Theme.warning)
            }

            SectionLabel(text: "Appearance").padding(.top, Theme.Space.s)
            Panel {
                FieldRow(title: "Theme") {
                    Picker("Theme", selection: $appearance) {
                        ForEach(Appearance.allCases) { option in
                            Text(option.title).tag(option.rawValue)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .tint(Theme.textPrimary)
                }
            }

            DestructiveButton(title: "Erase all data") { confirmsErase = true }
                .padding(.top, Theme.Space.l)

            Text("fini \(version)")
                .font(.footnote)
                .foregroundStyle(Theme.textTertiary)
                .frame(maxWidth: .infinity)
                .padding(.top, Theme.Space.s)
        }
        .navigationTitle("Settings")
        .sheet(isPresented: $showsBalance) {
            if let profile = profiles.first {
                BalanceSheet(current: bankBalance(profile))
            }
        }
        .confirmationDialog("Erase everything?", isPresented: $confirmsErase, titleVisibility: .visible) {
            Button("Erase all data", role: .destructive, action: erase)
        } message: {
            Text("This removes every entry, card, person, trip and setting from this device. It can't be undone.")
        }
        .onChange(of: cardAlerts) { _, isOn in remindersChanged(turnedOn: isOn) }
        .onChange(of: dailyReminder) { _, isOn in remindersChanged(turnedOn: isOn) }
        .onChange(of: reminderMinutes) { _, _ in remindersChanged(turnedOn: false) }
        .task {
            notificationsDenied = await NotificationScheduler.isDenied()
        }
    }

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    private var reminderTime: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(
                    bySettingHour: reminderMinutes / 60, minute: reminderMinutes % 60, second: 0, of: .now
                ) ?? .now
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                reminderMinutes = (parts.hour ?? 21) * 60 + (parts.minute ?? 0)
            }
        )
    }

    private func bankBalance(_ profile: Profile) -> Int {
        Ledger.bankBalance(
            opening: profile.openingBalanceMinor, entries: entries.map(\.snapshot), through: today.key
        )
    }

    private func currencyCodes(including current: String) -> [String] {
        var codes = Locale.commonISOCurrencyCodes
        if !codes.contains(current) { codes.insert(current, at: 0) }
        return codes
    }

    /// Asks for permission the first time a reminder is switched on, then
    /// rebuilds the schedule.
    private func remindersChanged(turnedOn: Bool) {
        let store = store
        let day = today.key
        Task {
            if turnedOn {
                let allowed = await NotificationScheduler.requestPermission()
                notificationsDenied = !allowed
            }
            NotificationScheduler.shared.refresh(store: store, today: day)
        }
    }

    private func erase() {
        store.eraseEverything()
        store.seedCategoriesIfNeeded()
        store.ensureProfile(today: today.key)
        app.sheet = nil
        app.section = .home
        app.selectedDay = today.key
        NotificationScheduler.shared.refresh(store: store, today: today.key)
    }
}

/// Corrects the bank balance to what the user says it is.
struct BalanceSheet: View {
    let current: Int

    @Environment(FiniStore.self) private var store
    @Environment(Today.self) private var today
    @Environment(\.currencyCode) private var currency

    @State private var amountText = ""
    @State private var didLoad = false

    var body: some View {
        SheetScaffold(
            title: "Bank balance",
            saveTitle: "Update",
            canSave: Amounts.parse(amountText, currency: currency) != current,
            onSave: {
                store.correctBalance(to: Amounts.parse(amountText, currency: currency), today: today.key)
            }
        ) {
            FieldGroup(footer: "fini works your balance out from what you've logged. If it has drifted from what your bank shows, enter the real figure and fini records the difference as a correction.") {
                AmountFieldRow(title: "In your bank now", text: $amountText)
            }
            Text("fini currently has \(money(current, currency)).")
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
        }
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            amountText = Amounts.text(minor: max(current, 0), currency: currency)
        }
    }
}

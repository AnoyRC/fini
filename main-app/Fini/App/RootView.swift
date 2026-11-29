import Combine
import FiniCore
import SwiftData
import SwiftUI

/// The top of the view tree. It picks the shell for the screen size, runs the
/// daily housekeeping, and presents the app-wide sheets.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(Today.self) private var today
    @Environment(FiniStore.self) private var store
    @Environment(AccountModel.self) private var account
    @Environment(SyncEngine.self) private var sync
    @Environment(ProModel.self) private var pro
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase

    @Query(filter: Profile.live) private var profiles: [Profile]
    @AppStorage("appearance") private var appearance = Appearance.dark.rawValue

    var body: some View {
        @Bindable var app = app

        Group {
            if let profile = profiles.first, !profile.onboardingDone {
                OnboardingView(profile: profile)
            } else if sizeClass == .compact {
                HomeView()
            } else {
                SplitShell()
            }
        }
        .environment(\.currencyCode, profiles.first?.currencyCode ?? "USD")
        .preferredColorScheme((Appearance(rawValue: appearance) ?? .dark).colorScheme)
        .tint(Theme.accent)
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                dayTick()
                sync.appBecameActive()
            case .background:
                sync.appWentToBackground()
            default:
                break
            }
        }
        .task {
            sync.onWillReplace = {
                // "Replace" is about to remove rows; close anything showing one.
                app.sheet = nil
                app.section = .home
                app.selectedDay = today.key
            }
            sync.appBecameActive()
            pro.start()
            // Debug only: ask the server for the plan now, to pick up a
            // switch made on the dev server.
            if LaunchOptions.checkPlan { await account.verifyPlan() }
        }
        // Purchases follow the account: signing in, out or deleting it moves them.
        .onChange(of: account.user?.id) { _, _ in
            Task { await pro.accountChanged() }
        }
        // Signing in or out, or the plan changing, turns sync on or off.
        .onChange(of: account.user) { _, _ in
            sync.accountChanged()
        }
        // Sync found data both here and in the account: ask once. "Not now"
        // leaves the question in Settings.
        .onChange(of: sync.status) { _, status in
            if case .needsChoice = status, !sync.choiceDismissed, app.sheet == nil {
                app.sheet = .syncChoice
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            dayTick()
        }
        .sheet(item: $app.sheet) { sheet in
            Group {
                switch sheet {
                case .entry(let mode):
                    EntryEditorView(mode: mode)
                case .hub:
                    HubView()
                case .confirm(let entry):
                    ConfirmAmountSheet(entry: entry)
                case .pending:
                    PendingConfirmationsSheet()
                case .syncChoice:
                    SyncChoiceSheet()
                }
            }
            .environment(\.currencyCode, profiles.first?.currencyCode ?? "USD")
            .preferredColorScheme((Appearance(rawValue: appearance) ?? .dark).colorScheme)
            .tint(Theme.accent)
        }
        .alert("Your data couldn't be opened", isPresented: $app.storageIsTemporary) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("fini is running without its saved data. Anything you add now won't be kept after you close the app.")
        }
    }

    /// Runs whenever the app comes to the front or the date changes: moves
    /// "today" forward and posts any recurring items that have come due.
    private func dayTick() {
        let wasOnToday = app.selectedDay == today.key
        let changed = today.refresh()
        if changed, wasOnToday {
            app.selectedDay = today.key
        }
        RecurringPoster(store: store).run(today: today.key)
        NotificationScheduler.shared.refresh(store: store, today: today.key)
        // Best effort and in the background: being offline changes nothing.
        Task {
            await account.refresh()
            // Picks up an account that couldn't be linked to the store earlier.
            await pro.accountChanged()
        }
    }
}

enum Appearance: String, CaseIterable, Identifiable {
    case system, dark, light

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "Match device"
        case .dark: "Dark"
        case .light: "Light"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .dark: .dark
        case .light: .light
        }
    }
}

/// iPad and Mac: a sidebar of sections with the chosen one beside it.
struct SplitShell: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app

        NavigationSplitView {
            List(selection: $app.section) {
                ForEach(AppSection.allCases) { section in
                    NavigationLink(value: section) {
                        Label(section.title, systemImage: section.symbol)
                    }
                }
            }
            .navigationTitle("fini")
            #if os(macOS)
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
            #endif
        } detail: {
            NavigationStack {
                SectionScreen(section: app.section ?? .home)
            }
            .id(app.section)
        }
    }
}

/// The screen for one section, used by both the sidebar and the menu sheet.
struct SectionScreen: View {
    let section: AppSection

    var body: some View {
        switch section {
        case .home: HomeView()
        case .cards: CardsView()
        case .people: PeopleView()
        case .trips: TripsView()
        case .recurring: RecurringView()
        case .breakdown: BreakdownView()
        case .settings: SettingsView()
        }
    }
}

/// The standard backdrop and width for a section's scrolling content.
struct ScreenScroll<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.l, content: content)
                .padding(.horizontal, Theme.Space.l)
                .padding(.top, Theme.Space.s)
                .padding(.bottom, Theme.Space.xxl)
                .frame(maxWidth: Theme.contentMaxWidth)
                .frame(maxWidth: .infinity)
        }
        .background(Theme.background.ignoresSafeArea())
        .scrollContentBackground(.hidden)
    }
}

import FiniCore
import OSLog
import SwiftData
import SwiftUI

@main
struct FiniApp: App {
    private let container: ModelContainer
    @State private var store: FiniStore
    @State private var today: Today
    @State private var app: AppModel
    @State private var account: AccountModel
    @State private var pro: ProModel
    @State private var sync: SyncEngine

    init() {
        let log = Logger(subsystem: "app.fini.Fini", category: "launch")
        var storageIsTemporary = false

        let container: ModelContainer
        do {
            container = try Persistence.makeContainer(inMemory: LaunchOptions.inMemory)
        } catch {
            // Keep the app usable rather than crashing; RootView tells the user.
            log.error("Opening the store failed: \(error.localizedDescription)")
            storageIsTemporary = true
            do {
                container = try Persistence.makeContainer(inMemory: true)
            } catch {
                fatalError("fini could not create even a temporary database: \(error)")
            }
        }
        self.container = container

        let store = FiniStore(context: container.mainContext)
        let today = Today()

        if LaunchOptions.reset { store.eraseEverything() }
        // A store made before sync existed: give its profile and default
        // categories the IDs every device uses for them.
        store.adoptDerivedIDsIfNeverSynced()
        store.seedCategoriesIfNeeded()
        store.ensureProfile(today: today.key)
        #if DEBUG
        if LaunchOptions.demo { DemoData.seedIfEmpty(store: store, today: today.key) }
        #endif
        RecurringPoster(store: store).run(today: today.key)

        let app = AppModel(today: today.key)
        app.storageIsTemporary = storageIsTemporary

        // The account is optional and never holds launch up: a saved session is
        // read from the Keychain here, and the server is only asked later.
        let account = AccountModel(
            config: .fromBundle(),
            store: LaunchOptions.inMemory ? MemorySessionStore() : KeychainSessionStore()
        )

        // fini Pro. RevenueCat starts under the signed-in account, if there is
        // one, so purchases are filed under it from the first moment.
        let linkedUserID = account.user?.id
        let pro = ProModel(
            client: RevenueCatClient.start(apiKey: account.config.revenueCatKey, appUserID: linkedUserID),
            account: account,
            linkedUserID: linkedUserID
        )

        // fini Pro sync. Rounds start by themselves only in the running app:
        // never under unit tests, which must not touch the network.
        let sync = SyncEngine(
            store: store,
            server: HTTPSyncServer(account: account),
            bindings: LaunchOptions.inMemory ? MemorySyncBindingStore() : DefaultsSyncBindingStore(),
            account: account,
            automatic: !LaunchOptions.isRunningTests,
            storeIsReal: !storageIsTemporary,
            afterApply: { [store, today] in
                RecurringPoster(store: store).run(today: today.key)
                NotificationScheduler.shared.refresh(store: store, today: today.key)
            }
        )
        if LaunchOptions.reset { sync.storeErased() }

        _store = State(initialValue: store)
        _sync = State(initialValue: sync)
        _account = State(initialValue: account)
        _pro = State(initialValue: pro)
        _today = State(initialValue: today)
        _app = State(initialValue: app)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(today)
                .environment(app)
                .environment(account)
                .environment(pro)
                .environment(sync)
                .modelContainer(container)
                #if os(macOS)
                .frame(minWidth: 760, minHeight: 600)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 1040, height: 760)
        #endif
    }
}

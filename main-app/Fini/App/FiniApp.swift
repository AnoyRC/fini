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
        store.seedCategoriesIfNeeded()
        store.ensureProfile(today: today.key)
        #if DEBUG
        if LaunchOptions.demo { DemoData.seedIfEmpty(store: store, today: today.key) }
        #endif
        RecurringPoster(store: store).run(today: today.key)

        let app = AppModel(today: today.key)
        app.storageIsTemporary = storageIsTemporary

        _store = State(initialValue: store)
        _today = State(initialValue: today)
        _app = State(initialValue: app)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(today)
                .environment(app)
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

import Foundation
import SwiftData

enum Persistence {
    static let schema = Schema([
        Profile.self,
        SpendCategory.self,
        Persona.self,
        CreditCard.self,
        Trip.self,
        RecurringRule.self,
        LedgerEntry.self,
        SplitShare.self,
    ])

    /// The on-disk store, or a throwaway in-memory one for tests and previews.
    static func makeContainer(inMemory: Bool = false) throws -> ModelContainer {
        let configuration: ModelConfiguration
        if inMemory {
            configuration = ModelConfiguration("Fini", schema: schema, isStoredInMemoryOnly: true)
        } else {
            configuration = ModelConfiguration("Fini", schema: schema, url: try storeURL())
        }
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    /// `Application Support/app.fini.Fini/Fini.store`. The folder is named
    /// after the app so an unsandboxed Mac build can't collide with another app.
    private static func storeURL() throws -> URL {
        let folder = URL.applicationSupportDirectory.appending(path: "app.fini.Fini", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "Fini.store")
    }
}

/// Debug-only switches passed as launch arguments, e.g. `-finiToday 2026-12-05`.
/// Launch arguments land in `UserDefaults` for that run only.
enum LaunchOptions {
    /// `-finiToday yyyy-MM-dd` pins "today", which is how date-driven behaviour is tested.
    static var todayOverride: String? {
        #if DEBUG
        UserDefaults.standard.string(forKey: "finiToday")
        #else
        nil
        #endif
    }

    /// True while the app is only running as the host for unit tests.
    static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// `-finiInMemory YES` keeps data in memory only. Unit tests always do,
    /// so running them never touches real data.
    static var inMemory: Bool {
        if isRunningTests { return true }
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "finiInMemory")
        #else
        return false
        #endif
    }

    /// `-finiReset YES` wipes the store at launch.
    static var reset: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "finiReset")
        #else
        false
        #endif
    }

    /// `-finiDevSignIn YES` makes the sign-in buttons use made-up identities
    /// from the local dev server (`npm run dev:fake` in server/) instead of
    /// Apple and Google, so the account flow can be tried in the simulator.
    static var devSignIn: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "finiDevSignIn")
        #else
        false
        #endif
    }

    /// `-finiAPI http://localhost:8787` points the app at another server for this run.
    static var apiOverride: String? {
        #if DEBUG
        UserDefaults.standard.string(forKey: "finiAPI")
        #else
        nil
        #endif
    }

    /// `-finiCheckPlan YES` asks the server for the account's plan at launch.
    /// The app otherwise asks at most once a day, so this is how it learns
    /// about a plan switched with `POST /dev/plan` on the dev server.
    static var checkPlan: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "finiCheckPlan")
        #else
        false
        #endif
    }

    /// `-finiDemo YES` fills an empty store with sample data.
    static var demo: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "finiDemo")
        #else
        false
        #endif
    }
}

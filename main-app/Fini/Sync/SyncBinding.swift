import Foundation

/// Which fini account this device's store syncs with, and how far through
/// that account's changes it has read.
struct SyncBinding: Codable, Equatable, Sendable {
    var userID: String
    /// The number of the last change taken from the server.
    var cursor: Int64
    var lastSyncedAt: Date?
    /// The server's epoch for the account when this device last read from
    /// it. A different one means the server deleted its copy, and this
    /// device sends everything again. Nil for bindings saved before epochs
    /// existed; they take the server's at the next round.
    var epoch: Int?
}

protocol SyncBindingStoring: AnyObject {
    func load() -> SyncBinding?
    func save(_ binding: SyncBinding)
    func clear()
}

/// Keeps the binding in `UserDefaults`, beside the store it describes. It
/// holds nothing secret.
final class DefaultsSyncBindingStore: SyncBindingStoring {
    private let defaults: UserDefaults
    private let key = "fini.syncBinding"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> SyncBinding? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(SyncBinding.self, from: $0) }
    }

    func save(_ binding: SyncBinding) {
        if let data = try? JSONEncoder().encode(binding) {
            defaults.set(data, forKey: key)
        }
    }

    func clear() {
        defaults.removeObject(forKey: key)
    }
}

/// Keeps the binding in memory only: for tests and `-finiInMemory`.
final class MemorySyncBindingStore: SyncBindingStoring {
    private var binding: SyncBinding?

    init(_ binding: SyncBinding? = nil) {
        self.binding = binding
    }

    func load() -> SyncBinding? { binding }
    func save(_ binding: SyncBinding) { self.binding = binding }
    func clear() { binding = nil }
}

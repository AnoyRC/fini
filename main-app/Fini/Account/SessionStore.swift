import Foundation
import Security

/// What a signed-in device keeps between launches: the token that renews its
/// session, and the last profile it saw so the account shows while offline.
struct StoredSession: Codable, Equatable, Sendable {
    var refreshToken: String
    var user: AccountUser
    /// When the server last confirmed this session. Optional so sessions saved
    /// before this field existed still load.
    var checkedAt: Date?
    /// The current access token and when it runs out, so a relaunch within
    /// its hour doesn't have to swap the refresh token for a new one.
    var accessToken: String?
    var accessTokenExpiresAt: Date?
}

protocol SessionStoring: Sendable {
    func load() -> StoredSession?
    func save(_ session: StoredSession)
    func clear()
}

/// Keeps the session in the Keychain, which is where a credential belongs.
struct KeychainSessionStore: SessionStoring {
    private let service = "app.fini.Fini.session"
    private let account = "current"

    private var query: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
    }

    func load() -> StoredSession? {
        var lookup = query
        lookup[kSecReturnData] = true
        lookup[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(StoredSession.self, from: data)
    }

    func save(_ session: StoredSession) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        let attributes: [CFString: Any] = [
            kSecValueData: data,
            // Readable in the background after the first unlock, never synced
            // to other devices: each device signs in for itself.
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
        }
    }

    func clear() {
        SecItemDelete(query as CFDictionary)
    }
}

/// Keeps the session in memory only: for tests, previews and `-finiInMemory`.
final class MemorySessionStore: SessionStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var session: StoredSession?

    init(_ session: StoredSession? = nil) {
        self.session = session
    }

    func load() -> StoredSession? {
        lock.withLock { session }
    }

    func save(_ session: StoredSession) {
        lock.withLock { self.session = session }
    }

    func clear() {
        lock.withLock { session = nil }
    }
}

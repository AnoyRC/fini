import CryptoKit
import Foundation

// The pure parts of fini Pro sync: stamps, the merge rule, and the IDs every
// device works out the same way. The server runs the same merge rule; both
// test suites check it against Tests/FiniCoreTests/Fixtures/sync-merge-cases.json.

/// Stamps travel as whole milliseconds since 1970, so the app, the server and
/// Postgres always agree on whether two of them are equal. Compare stamps
/// with `millis`, never with `Date ==`.
public enum SyncStamp {
    public static func millis(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    public static func date(_ millis: Int64) -> Date {
        Date(timeIntervalSince1970: Double(millis) / 1000)
    }

    /// The same moment, cut to a whole millisecond.
    public static func rounded(_ date: Date) -> Date {
        self.date(millis(date))
    }

    /// The stamp for an edit made `now` to a row stamped `old`: now, or one
    /// millisecond past `old` if that is later. A stamp only ever moves
    /// forward, so an edit made just after pulling a row from a device whose
    /// clock runs fast is never mistaken for an older one.
    public static func next(after old: Date, now: Date) -> Date {
        date(max(millis(now), millis(old) + 1))
    }

    /// Rows the app makes by itself (the profile, the default categories,
    /// entries posted by a rule) start here, so anything a person did wins.
    public static let floor = Date(timeIntervalSince1970: 0)
}

/// The two stamps the merge rule looks at, in milliseconds.
public struct SyncStamps: Equatable, Sendable, Codable {
    public var updatedAt: Int64
    public var deletedAt: Int64?

    public init(updatedAt: Int64, deletedAt: Int64?) {
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }
}

public enum SyncMerge {
    /// Whether the device's copy of a record replaces the server's.
    ///
    /// A delete always wins and is final; otherwise the later `updatedAt`
    /// wins; a tie goes to the server.
    public static func deviceWins(server: SyncStamps?, device: SyncStamps) -> Bool {
        guard let server else { return true }
        if server.deletedAt != nil { return false }
        if device.deletedAt != nil { return true }
        return device.updatedAt > server.updatedAt
    }
}

/// IDs for rows that every device creates by itself. If each device gave
/// them random IDs, the first sync would double them; these come out the
/// same everywhere.
///
/// Each is a version 5 UUID (SHA-1, RFC 9562) over a fixed namespace and a name.
public enum DerivedID {
    public static let namespace = UUID(uuidString: "6f1a2c5e-3b7d-4e89-9a41-f1e1c0de0001")!

    /// The one profile.
    public static var profile: UUID { uuid5(name: "profile") }

    /// A default category, e.g. `category(kind: .expense, name: "Food")`.
    public static func category(kind: EntryKind, name: String) -> UUID {
        uuid5(name: "category:\(kind.rawValue):\(name)")
    }

    /// The entry a rule posts for one occurrence. `key` is the occurrence key
    /// exactly as stored (`BudgetEngine.occurrenceKey`).
    public static func occurrence(_ key: String) -> UUID {
        uuid5(name: "occurrence:\(key)")
    }

    public static func uuid5(namespace: UUID = namespace, name: String) -> UUID {
        let space = namespace.uuid
        var input = Data([
            space.0, space.1, space.2, space.3, space.4, space.5, space.6, space.7,
            space.8, space.9, space.10, space.11, space.12, space.13, space.14, space.15,
        ])
        input.append(Data(name.utf8))
        var bytes = Array(Insecure.SHA1.hash(data: input).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // version 5
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC 9562 variant
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}

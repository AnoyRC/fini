import Foundation

/// One page of "changes since X".
struct SyncPage: Decodable, Sendable {
    var changes: [SyncChange]
    /// The number of the last change returned, or the one asked from.
    var cursor: Int64
    var more: Bool
    /// Goes up each time the server deletes the account's synced copy (a
    /// month after Pro ends). Nil from a server that doesn't say.
    var epoch: Int?
}

/// fini's sync endpoints. Tests use an in-memory stand-in.
@MainActor
protocol SyncServer: AnyObject {
    /// Records changed since `after`, oldest first.
    func pull(after: Int64, limit: Int) async throws -> SyncPage
    /// Sends changes. Returns the server's copy of every record where the
    /// server's copy won.
    func push(_ changes: [SyncChange]) async throws -> [SyncChange]
}

/// The record format this build writes. Raise it when a field is added that
/// an older app would drop by saving a record back without it.
let syncSchemaVersion = 1

/// The real endpoints, called with the signed-in account's session.
@MainActor
final class HTTPSyncServer: SyncServer {
    private let account: AccountModel

    init(account: AccountModel) {
        self.account = account
    }

    private struct PushBody: Encodable, Sendable {
        let schema: Int
        let changes: [SyncChange]
    }

    private struct PushReply: Decodable, Sendable {
        let conflicts: [SyncChange]
    }

    func pull(after: Int64, limit: Int) async throws -> SyncPage {
        let (client, token) = try await account.authorizedClient()
        do {
            return try await client.get("/v1/sync/changes?after=\(after)&limit=\(limit)&schema=\(syncSchemaVersion)", token: token)
        } catch {
            account.requestFailed(error)
            throw error
        }
    }

    func push(_ changes: [SyncChange]) async throws -> [SyncChange] {
        let (client, token) = try await account.authorizedClient()
        do {
            let reply: PushReply = try await client.post(
                "/v1/sync/changes", body: PushBody(schema: syncSchemaVersion, changes: changes), token: token
            )
            return reply.conflicts
        } catch {
            account.requestFailed(error)
            throw error
        }
    }
}

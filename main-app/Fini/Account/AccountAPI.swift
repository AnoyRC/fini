import Foundation

/// A fini account as the server describes it.
struct AccountUser: Codable, Equatable, Sendable {
    enum Plan: String, Codable, Sendable {
        case free, pro

        /// A plan this build doesn't know yet counts as free rather than failing to load.
        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Plan(rawValue: raw) ?? .free
        }
    }

    let id: String
    var displayName: String
    var email: String?
    var plan: Plan
    /// How this person can sign in: "apple", "google".
    var providers: [String]
}

/// What the server sends back after signing in or refreshing.
struct SessionReply: Decodable, Sendable {
    let accessToken: String
    let accessTokenExpiresIn: Int
    let refreshToken: String
    let user: AccountUser
}

enum APIError: Error, Equatable {
    /// No connection, a timeout, or the server is down. Never a reason to sign anyone out.
    case unreachable
    /// The server answered with an error it explained.
    case server(status: Int, code: String, message: String)
    /// The server answered with something this build can't read.
    case invalidResponse
    /// No server is configured for this build, or nobody is signed in.
    case unavailable

    /// True when the server says this device's session is over, as opposed to
    /// a request that merely failed.
    var endsSession: Bool {
        guard case .server(let status, let code, _) = self, status == 401 else { return false }
        return code == "invalid_refresh_token" || code == "invalid_access_token"
    }

    /// A sentence fit to show the user.
    var userMessage: String {
        switch self {
        case .unreachable:
            "Couldn't reach fini's server. Check your connection and try again."
        case .server(_, _, let message) where !message.isEmpty:
            message
        case .server, .invalidResponse:
            "Something went wrong on fini's server. Try again in a moment."
        case .unavailable:
            "Accounts aren't available in this build."
        }
    }
}

/// How requests leave the app. Tests swap in a stand-in.
protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        return (data, http)
    }
}

/// A thin JSON client for fini's server.
struct APIClient: Sendable {
    let baseURL: URL
    let transport: any HTTPTransport

    private struct ErrorReply: Decodable {
        struct Detail: Decodable {
            let code: String
            let message: String
        }
        let error: Detail
    }

    func post<Reply: Decodable>(_ path: String, body: some Encodable & Sendable, token: String? = nil) async throws -> Reply {
        try decode(await send("POST", path, body: JSONEncoder().encode(body), token: token))
    }

    func post(_ path: String, body: some Encodable & Sendable) async throws {
        _ = try await send("POST", path, body: JSONEncoder().encode(body), token: nil)
    }

    func get<Reply: Decodable>(_ path: String, token: String) async throws -> Reply {
        try decode(await send("GET", path, body: nil, token: token))
    }

    func delete(_ path: String, token: String) async throws {
        _ = try await send("DELETE", path, body: nil, token: token)
    }

    private func decode<Reply: Decodable>(_ data: Data) throws -> Reply {
        do {
            return try JSONDecoder().decode(Reply.self, from: data)
        } catch {
            throw APIError.invalidResponse
        }
    }

    private func send(_ method: String, _ path: String, body: Data?, token: String?) async throws -> Data {
        guard let url = URL(string: path, relativeTo: baseURL) else { throw APIError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch let error as APIError {
            throw error
        } catch {
            // Anything that stopped the request getting an answer.
            throw APIError.unreachable
        }

        guard (200..<300).contains(response.statusCode) else {
            if let reply = try? JSONDecoder().decode(ErrorReply.self, from: data) {
                throw APIError.server(status: response.statusCode, code: reply.error.code, message: reply.error.message)
            }
            throw APIError.server(status: response.statusCode, code: "unknown", message: "")
        }
        return data
    }
}

import Foundation

/// Sends HTTP requests. `URLSession` in the app, a fake server in tests.
public protocol Transport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: Transport {
    let session: URLSession
    public init(timeout: TimeInterval = 20) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.waitsForConnectivity = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
    }
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.offline }
        return (data, http)
    }
}

public enum APIError: Error, Equatable, Sendable {
    /// No answer: no network, server down, timeout. Retry later; nothing was refused.
    case offline
    /// The tokens are gone or were revoked: the user must sign in again.
    case signedOut
    /// 409: a newer version exists, or an integrity rule (a billed session) refused the write.
    case conflict(String)
    /// 402: the workspace is read-only (its plan ended). Writes wait until access is back; nothing is dropped.
    case planRequired(String)
    /// The server refused the request for good (400, 403, 404, 415, 422).
    case rejected(status: Int, message: String)
    /// 5xx or 429: the server answered but could not do it now.
    case unavailable(status: Int)
    case invalidResponse
}

/// The REST API of one Ballast server (`<base>/api/v1`), authenticated with OAuth tokens.
public actor BallastAPI {
    public let base: URL
    let transport: Transport
    let auth: AuthSession

    public init(base: URL, auth: AuthSession, transport: Transport = URLSessionTransport()) {
        self.base = base
        self.auth = auth
        self.transport = transport
    }

    // MARK: Endpoints

    public func clients() async throws -> [Client] { try await get("clients") }

    /// The account and its access, or nil from a server that doesn't publish it (404).
    public func account() async throws -> AccountInfo? {
        do {
            return try await get("account")
        } catch APIError.rejected(status: 404, _) {
            return nil
        }
    }

    /// The ids of every project, archived ones included: the server never deletes one.
    public func projectIds() async throws -> Set<UUID> {
        struct Row: Decodable { var id: UUID }
        let rows: [Row] = try await get("projects", query: ["includeArchived": "true"])
        return Set(rows.map(\.id))
    }

    /// Every statement, the latest period first.
    public func statements() async throws -> [Statement] { try await get("statements") }

    /// Per client, the finished sessions of your own work no statement holds yet.
    public func unbilled() async throws -> [Unbilled] { try await get("time/unbilled") }

    public func changes(since cursor: Int64, limit: Int = 500) async throws -> ChangePage {
        try await get("time/changes", query: ["since": String(cursor), "limit": String(limit)])
    }

    /// The session, or nil when it does not exist or was deleted.
    public func entry(_ id: UUID) async throws -> TimeEntry? {
        do {
            return try await get("time/entries/\(id.uuidString.lowercased())")
        } catch APIError.rejected(status: 404, _) {
            return nil
        }
    }

    /// The sync write: creates the session under `id` or updates it from `version`.
    public func put(_ id: UUID, _ input: EntryInput, ifMatch version: Int?) async throws -> TimeEntry {
        var headers = ["Content-Type": "application/json"]
        if let version, version > 0 { headers["If-Match"] = "\"\(version)\"" }
        let body = try JSONEncoder.ballast.encode(input)
        let data = try await send("PUT", "time/entries/\(id.uuidString.lowercased())", body: body, headers: headers)
        return try JSONDecoder.ballast.decode(Envelope<TimeEntry>.self, from: data).data
    }

    public func delete(_ id: UUID, ifMatch version: Int?) async throws {
        var headers: [String: String] = [:]
        if let version, version > 0 { headers["If-Match"] = "\"\(version)\"" }
        do {
            _ = try await send("DELETE", "time/entries/\(id.uuidString.lowercased())", headers: headers)
        } catch APIError.rejected(status: 404, _) {
            // Never reached the server, or already gone: nothing to delete.
        }
    }

    // MARK: Plumbing

    func get<T: Decodable>(_ path: String, query: [String: String] = [:]) async throws -> T {
        try Self.unwrap(T.self, from: try await send("GET", path, query: query))
    }

    /// The `data` of Ballast's `{ "data": … }` envelope.
    static func unwrap<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder.ballast.decode(Envelope<T>.self, from: data).data
        } catch {
            throw APIError.invalidResponse
        }
    }

    func send(
        _ method: String, _ path: String, query: [String: String] = [:], body: Data? = nil,
        headers: [String: String] = [:]
    ) async throws -> Data {
        var components = URLComponents(url: base.appending(path: "api/v1/\(path)"), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query.sorted { $0.key < $1.key }.map(URLQueryItem.init) }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }

        for attempt in 0..<2 {
            let token = try await auth.accessToken(forceRefresh: attempt > 0)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await Self.perform(request, transport)
            if response.statusCode == 401 && attempt == 0 { continue }
            return try Self.check(data, response)
        }
        throw APIError.signedOut
    }

    static func perform(_ request: URLRequest, _ transport: Transport) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await transport.send(request)
        } catch let error as APIError {
            throw error
        } catch {
            throw APIError.offline
        }
    }

    static func check(_ data: Data, _ response: HTTPURLResponse) throws -> Data {
        switch response.statusCode {
        case 200..<300: return data
        case 401: throw APIError.signedOut
        case 402: throw APIError.planRequired(problemTitle(data))
        case 409: throw APIError.conflict(problemTitle(data))
        case 429, 500...: throw APIError.unavailable(status: response.statusCode)
        default: throw APIError.rejected(status: response.statusCode, message: problemTitle(data))
        }
    }

    /// The `title` of an RFC 9457 problem body.
    static func problemTitle(_ data: Data) -> String {
        struct Problem: Decodable { var title: String? }
        return (try? JSONDecoder().decode(Problem.self, from: data))?.title ?? ""
    }
}

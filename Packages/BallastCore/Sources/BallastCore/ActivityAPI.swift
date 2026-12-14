import Foundation

/// A service connected to the server (GitHub, Linear, Slack…), configured on the web. `GET /activity/connectors`.
public struct Connector: Decodable, Sendable, Hashable, Identifiable {
    /// A string the server may extend: one this version doesn't know decodes as itself (the standard library's
    /// `RawRepresentable` decoding, with an initializer that never fails).
    public struct Status: RawRepresentable, Codable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public static let ok = Status(rawValue: "ok")
        public static let error = Status(rawValue: "error")
        public static let needsAuth = Status(rawValue: "needs_auth")
    }

    public var id: String
    public var name: String
    public var connected: Bool
    public var account: String?
    public var status: Status?
    public var lastSyncedAt: Date?
}

/// Something a connected service recorded: a commit, a pull request, an issue, a message… `GET /activity/events`.
/// Only what the Mac reads is decoded (its kind and other hints are the server's).
public struct ConnectorEvent: Decodable, Sendable, Hashable, Identifiable {
    /// What ties the event to a thread of work.
    public struct Hints: Decodable, Sendable, Hashable {
        public var repository: String?
        public var branch: String?
        public var issue: String?

        public init(repository: String? = nil, branch: String? = nil, issue: String? = nil) {
            self.repository = repository
            self.branch = branch
            self.issue = issue
        }
    }

    public var id: String
    public var provider: String
    public var at: Date
    public var endAt: Date?
    public var title: String
    public var hints: Hints
    public var projectId: UUID?
    /// The client, when the server attributes the event to a client (with or without a project).
    public var clientId: UUID?

    enum CodingKeys: String, CodingKey { case id, provider, at, endAt, title, hints, projectId, clientId }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        provider = try c.decode(String.self, forKey: .provider)
        at = try c.decode(Date.self, forKey: .at)
        endAt = try c.decodeIfPresent(Date.self, forKey: .endAt)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        hints = try c.decodeIfPresent(Hints.self, forKey: .hints) ?? Hints()
        // A project id the Mac can't read is no project, not a broken answer.
        projectId = (try? c.decodeIfPresent(String.self, forKey: .projectId)).flatMap { $0.flatMap(UUID.init) }
        clientId = (try? c.decodeIfPresent(String.self, forKey: .clientId)).flatMap { $0.flatMap(UUID.init) }
    }
}

/// The body of `POST /time/describe`.
public struct DescribeRequest: Encodable, Sendable {
    public struct Local: Encodable, Sendable {
        /// A condensed timeline of this Mac's activity, at most 4000 characters.
        public var timeline: String
    }
    public var from: Date
    public var to: Date
    public var projectId: UUID?
    public var entryId: UUID?
    public var local: Local?

    public init(from: Date, to: Date, projectId: UUID?, entryId: UUID?, timeline: String?) {
        self.from = from
        self.to = to
        self.projectId = projectId
        self.entryId = entryId
        local = timeline.map { Local(timeline: String($0.prefix(4000))) }
    }
}

/// The server's proposed description for a session.
public struct DescribeAnswer: Decodable, Sendable, Hashable {
    public struct Continues: Decodable, Sendable, Hashable {
        public var entryId: UUID
        public var title: String
    }
    public struct Source: Decodable, Sendable, Hashable {
        public var provider: String
        public var title: String
    }
    public var title: String
    public var continues: Continues?
    public var sources: [Source]

    enum CodingKeys: String, CodingKey { case title, continues, sources }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        continues = try? c.decodeIfPresent(Continues.self, forKey: .continues)
        sources = try c.decodeIfPresent([Source].self, forKey: .sources) ?? []
    }
}

extension BallastAPI {
    public func connectors() async throws -> [Connector] {
        struct Answer: Decodable { var connectors: [Connector] }
        let answer: Answer = try await get("activity/connectors")
        return answer.connectors
    }

    /// What the connected services recorded in `interval` (at most 31 days).
    public func activityEvents(in interval: DateInterval, projectId: UUID? = nil) async throws -> [ConnectorEvent] {
        struct Answer: Decodable { var events: [ConnectorEvent] }
        var query = ["from": ISO8601.format(interval.start), "to": ISO8601.format(interval.end)]
        if let projectId { query["projectId"] = projectId.uuidString.lowercased() }
        let answer: Answer = try await get("activity/events", query: query)
        return answer.events
    }

    /// Throws `DescribeUnavailable` when the server has no model configured (503).
    public func describe(_ request: DescribeRequest) async throws -> DescribeAnswer {
        let body = try JSONEncoder.ballast.encode(request)
        do {
            let data = try await send(
                "POST", "time/describe", body: body, headers: ["Content-Type": "application/json"])
            return try Self.unwrap(DescribeAnswer.self, from: data)
        } catch APIError.unavailable(status: 503) {
            throw DescribeUnavailable()
        }
    }
}

/// The server can't write descriptions: no model is configured on it.
public struct DescribeUnavailable: Error, Equatable, Sendable {
    public init() {}
}

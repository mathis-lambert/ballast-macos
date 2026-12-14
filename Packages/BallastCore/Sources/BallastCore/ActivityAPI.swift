import Foundation

/// A string the server may extend: a value this version doesn't know decodes as itself instead of failing.
public protocol OpenValue: RawRepresentable, Codable, Hashable, Sendable where RawValue == String {
    init(rawValue: String)
}

extension OpenValue {
    public init(from decoder: Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// A service connected to the server (GitHub, Linear, Slack…), configured on the web. `GET /activity/connectors`.
public struct Connector: Decodable, Sendable, Hashable, Identifiable {
    public struct Status: OpenValue {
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
public struct ConnectorEvent: Decodable, Sendable, Hashable, Identifiable {
    public struct Kind: OpenValue {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public static let commit = Kind(rawValue: "commit")
        public static let pullRequest = Kind(rawValue: "pull_request")
        public static let review = Kind(rawValue: "review")
        public static let issue = Kind(rawValue: "issue")
        public static let comment = Kind(rawValue: "comment")
        public static let message = Kind(rawValue: "message")
        public static let deploy = Kind(rawValue: "deploy")
        public static let incident = Kind(rawValue: "incident")
        public static let page = Kind(rawValue: "page")
    }

    public struct Hints: Decodable, Sendable, Hashable {
        public var repository: String?
        public var branch: String?
        public var issue: String?
        public var channel: String?
        public var team: String?
        public var project: String?
        public var page: String?
    }

    public var id: String
    public var provider: String
    public var kind: Kind
    public var at: Date
    public var endAt: Date?
    public var title: String
    public var url: String?
    public var hints: Hints
    public var projectId: UUID?

    enum CodingKeys: String, CodingKey { case id, provider, kind, at, endAt, title, url, hints, projectId }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        provider = try c.decode(String.self, forKey: .provider)
        kind = try c.decode(Kind.self, forKey: .kind)
        at = try c.decode(Date.self, forKey: .at)
        endAt = try c.decodeIfPresent(Date.self, forKey: .endAt)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        url = try c.decodeIfPresent(String.self, forKey: .url)
        hints =
            try c.decodeIfPresent(Hints.self, forKey: .hints)
            ?? Hints(repository: nil, branch: nil, issue: nil, channel: nil, team: nil, project: nil, page: nil)
        // A project id the Mac can't read is no project, not a broken answer.
        projectId = (try? c.decodeIfPresent(String.self, forKey: .projectId)).flatMap { $0.flatMap(UUID.init) }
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
        public var kind: ConnectorEvent.Kind
        public var title: String
        public var url: String?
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

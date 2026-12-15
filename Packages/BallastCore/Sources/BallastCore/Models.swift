import Foundation

/// A client of the business, as `GET /clients` returns it (only what the Mac app shows).
public struct Client: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var currency: String
    /// The language of the client's statements ("fr", "en"): session descriptions are written in it.
    public var language: String?

    public init(id: UUID, name: String, currency: String = "EUR", language: String? = nil) {
        self.id = id
        self.name = name
        self.currency = currency
        self.language = language
    }
}

/// What time is tracked against. Arrives through the change feed.
public struct Project: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var clientId: UUID
    public var name: String
    /// One of Ballast's `PROJECT_COLORS` (coral, orange, gold, lime, green, teal, cyan, blue, indigo, purple,
    /// pink, slate). Unknown names fall back to slate in the interface.
    public var color: String
    public var billable: Bool
    public var hourlyRate: String?
    public var currency: String?
    public var archivedAt: Date?
    public var seq: Int64

    public var archived: Bool { archivedAt != nil }

    public init(
        id: UUID, clientId: UUID, name: String, color: String = "blue", billable: Bool = true,
        hourlyRate: String? = nil, currency: String? = nil, archivedAt: Date? = nil, seq: Int64 = 0
    ) {
        self.id = id
        self.clientId = clientId
        self.name = name
        self.color = color
        self.billable = billable
        self.hourlyRate = hourlyRate
        self.currency = currency
        self.archivedAt = archivedAt
        self.seq = seq
    }
}

/// Who worked: you, or a coding agent on its own (shown on statements apart, billed only if the client says so).
public enum EntryKind: String, Codable, Sendable, Hashable {
    case work, agent
}

/// A session, as the server stores it. Locally it is mirrored with its sync state (`LocalEntry`).
public struct TimeEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var projectId: UUID
    public var kind: EntryKind
    public var title: String
    public var startedAt: Date
    /// Nil while the timer runs.
    public var endedAt: Date?
    public var billable: Bool
    /// Decimal string, frozen when the session was recorded. Empty for a session created offline until the
    /// server resolves it.
    public var hourlyRate: String
    public var currency: String
    /// The statement that holds it: a draft reserves it, a statement handed off freezes it.
    public var statementId: UUID?
    public var version: Int
    public var seq: Int64
    public var deletedAt: Date?
    public var updatedAt: Date

    public init(
        id: UUID = UUID(), projectId: UUID, kind: EntryKind = .work, title: String = "", startedAt: Date,
        endedAt: Date? = nil, billable: Bool = true, hourlyRate: String = "", currency: String = "",
        statementId: UUID? = nil,
        version: Int = 0, seq: Int64 = 0, deletedAt: Date? = nil, updatedAt: Date = .now
    ) {
        self.id = id
        self.projectId = projectId
        self.kind = kind
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.billable = billable
        self.hourlyRate = hourlyRate
        self.currency = currency
        self.statementId = statementId
        self.version = version
        self.seq = seq
        self.deletedAt = deletedAt
        self.updatedAt = updatedAt
    }

    public var isRunning: Bool { endedAt == nil && deletedAt == nil }
    /// In a statement. Only a statement handed off freezes it, but a draft's lines were drawn from it, so the app
    /// treats every held session as read-only (change it on the web, where the draft is) and lets the server decide.
    public var isHeld: Bool { statementId != nil }

    public func seconds(at now: Date = .now) -> TimeInterval {
        max(0, (endedAt ?? now).timeIntervalSince(startedAt))
    }

    /// The fields a client may write (`timeEntryInput` on the server).
    public var input: EntryInput {
        EntryInput(
            projectId: projectId, kind: kind, title: title, startedAt: startedAt, endedAt: endedAt, billable: billable)
    }
}

/// The body of `PUT /time/entries/{id}`. Rate and currency are left to the server, which keeps them while the
/// project does not change.
public struct EntryInput: Codable, Sendable, Hashable {
    public var projectId: UUID
    public var kind: EntryKind?
    public var title: String
    public var startedAt: Date
    public var endedAt: Date?
    public var billable: Bool?

    public init(
        projectId: UUID, kind: EntryKind? = nil, title: String, startedAt: Date, endedAt: Date?, billable: Bool? = nil
    ) {
        self.projectId = projectId
        self.kind = kind
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.billable = billable
    }

    // `endedAt: null` must be sent explicitly: it means "running".
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(projectId, forKey: .projectId)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encode(title, forKey: .title)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(endedAt, forKey: .endedAt)
        try c.encodeIfPresent(billable, forKey: .billable)
    }
}

/// Where a statement stands: a draft to review, handed off to the billing tool, billed there, or cancelled.
public enum StatementState: String, Codable, Sendable, Hashable {
    case draft
    case handedOff = "handed_off"
    case billed, cancelled
}

/// A client's period as handed to a billing tool, as `GET /statements` lists it (what the Mac app shows).
public struct Statement: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var clientId: UUID
    public var clientName: String?
    /// "YYYY-MM-DD", both included.
    public var periodFrom: String
    public var periodTo: String
    public var state: StatementState
    public var title: String
    /// Decimal string, before tax.
    public var total: String
    public var currency: String
    /// The document's number in the billing tool, once known.
    public var externalNumber: String?

    public init(
        id: UUID, clientId: UUID, clientName: String? = nil, periodFrom: String, periodTo: String,
        state: StatementState = .draft, title: String = "", total: String = "0", currency: String = "EUR",
        externalNumber: String? = nil
    ) {
        self.id = id
        self.clientId = clientId
        self.clientName = clientName
        self.periodFrom = periodFrom
        self.periodTo = periodTo
        self.state = state
        self.title = title
        self.total = total
        self.currency = currency
        self.externalNumber = externalNumber
    }
}

/// A client's finished, billable sessions of your own work that no statement holds yet (`GET /time/unbilled`).
public struct Unbilled: Codable, Sendable, Hashable, Identifiable {
    public var clientId: UUID
    public var clientName: String
    /// Decimal string.
    public var hours: String
    public var sessions: Int
    /// Working days ("YYYY-MM-DD") of the first and last of them.
    public var from: String
    public var to: String
    public var id: UUID { clientId }

    public init(clientId: UUID, clientName: String, hours: String, sessions: Int, from: String, to: String) {
        self.clientId = clientId
        self.clientName = clientName
        self.hours = hours
        self.sessions = sessions
        self.from = from
        self.to = to
    }
}

/// The body of `POST /statements`: a draft of the client's unbilled sessions in the period.
public struct StatementRequest: Codable, Sendable, Hashable {
    public var clientId: UUID
    public var from: String
    public var to: String
    /// Word the lines with the server's language model (when it has one).
    public var describe: Bool

    public init(clientId: UUID, from: String, to: String, describe: Bool = true) {
        self.clientId = clientId
        self.from = from
        self.to = to
        self.describe = describe
    }
}

/// One page of `GET /time/changes`.
public struct ChangePage: Codable, Sendable {
    public var projects: [Project]
    public var entries: [TimeEntry]
    public var cursor: Int64
    public var more: Bool
}

/// The `{ "data": … }` envelope of every API answer.
struct Envelope<T: Decodable>: Decodable { var data: T }

extension JSONDecoder {
    /// Ballast sends instants as ISO 8601 with milliseconds (`2026-12-11T09:30:00.000Z`).
    public static let ballast: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let string = try decoder.singleValueContainer().decode(String.self)
            if let date = ISO8601.parse(string) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date"))
        }
        return decoder
    }()
}

extension JSONEncoder {
    public static let ballast: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(ISO8601.format(date))
        }
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
}

public enum ISO8601 {
    public static func parse(_ string: String) -> Date? {
        (try? Date(string, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(string, strategy: Date.ISO8601FormatStyle()))
    }
    public static func format(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}

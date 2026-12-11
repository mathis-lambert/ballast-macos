import Foundation

/// A client of the business, as `GET /clients` returns it (only what the Mac app shows).
public struct Client: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var legalName: String
    public var displayName: String?
    public var currency: String

    public var name: String { displayName?.isEmpty == false ? displayName! : legalName }

    public init(id: UUID, legalName: String, displayName: String? = nil, currency: String = "EUR") {
        self.id = id
        self.legalName = legalName
        self.displayName = displayName
        self.currency = currency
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

/// A session, as the server stores it. Locally it is mirrored with its sync state (`LocalEntry`).
public struct TimeEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var projectId: UUID
    public var title: String
    public var startedAt: Date
    /// Nil while the timer runs.
    public var endedAt: Date?
    public var billable: Bool
    /// Decimal string, frozen when the session was recorded. Empty for a session created offline until the
    /// server resolves it.
    public var hourlyRate: String
    public var currency: String
    /// The invoice that bills it: a draft reserves it, an issued invoice freezes it.
    public var invoiceId: UUID?
    public var version: Int
    public var seq: Int64
    public var deletedAt: Date?
    public var updatedAt: Date

    public init(
        id: UUID = UUID(), projectId: UUID, title: String = "", startedAt: Date, endedAt: Date? = nil,
        billable: Bool = true, hourlyRate: String = "", currency: String = "", invoiceId: UUID? = nil,
        version: Int = 0, seq: Int64 = 0, deletedAt: Date? = nil, updatedAt: Date = .now
    ) {
        self.id = id
        self.projectId = projectId
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.billable = billable
        self.hourlyRate = hourlyRate
        self.currency = currency
        self.invoiceId = invoiceId
        self.version = version
        self.seq = seq
        self.deletedAt = deletedAt
        self.updatedAt = updatedAt
    }

    public var isRunning: Bool { endedAt == nil && deletedAt == nil }
    /// Held by an invoice. Only an issued invoice freezes it, but the app can't tell drafts apart, so it
    /// treats every billed session as read-only and lets the server decide.
    public var isBilled: Bool { invoiceId != nil }

    public func seconds(at now: Date = .now) -> TimeInterval {
        max(0, (endedAt ?? now).timeIntervalSince(startedAt))
    }

    /// The fields a client may write (`timeEntryInput` on the server).
    public var input: EntryInput {
        EntryInput(projectId: projectId, title: title, startedAt: startedAt, endedAt: endedAt, billable: billable)
    }
}

/// The body of `PUT /time/entries/{id}`. Rate and currency are left to the server, which keeps them while the
/// project does not change.
public struct EntryInput: Codable, Sendable, Hashable {
    public var projectId: UUID
    public var title: String
    public var startedAt: Date
    public var endedAt: Date?
    public var billable: Bool?

    public init(projectId: UUID, title: String, startedAt: Date, endedAt: Date?, billable: Bool? = nil) {
        self.projectId = projectId
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.billable = billable
    }

    // `endedAt: null` must be sent explicitly: it means "running".
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(projectId, forKey: .projectId)
        try c.encode(title, forKey: .title)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(endedAt, forKey: .endedAt)
        try c.encodeIfPresent(billable, forKey: .billable)
    }
}

/// One page of `GET /time/changes`.
public struct ChangePage: Codable, Sendable {
    public var projects: [Project]
    public var entries: [TimeEntry]
    public var cursor: Int64
    public var more: Bool
}

/// `GET /time/budgets`: a contract in force and how much of its current period is used.
public struct BudgetUsage: Codable, Sendable, Hashable, Identifiable {
    public var contractId: UUID
    public var clientId: UUID
    public var projectId: UUID?
    /// Civil days, `YYYY-MM-DD`, inclusive.
    public var from: String
    public var to: String
    public var volumeHours: String
    public var usedHours: String
    public var remainingHours: String
    public var percent: String
    public var state: String
    public var id: UUID { contractId }
}

/// `GET /time/unbilled`: finished, billable sessions no invoice holds yet, for one client.
public struct UnbilledByClient: Codable, Sendable, Hashable, Identifiable {
    public var clientId: UUID
    public var clientName: String
    public var hours: String
    /// Value per currency code.
    public var value: [String: String]
    public var sessions: Int
    public var id: UUID { clientId }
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

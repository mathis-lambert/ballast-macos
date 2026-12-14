import BallastCore
import Foundation

/// Something to review: a stretch of time the engine noticed. Only a suggestion the user accepts becomes a
/// session on the server.
public struct Suggestion: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// Away while the timer ran: keep, remove or stop then.
        case idle
        /// A timer running unusually long, or across the night.
        case longTimer
        /// Work a source saw that no session covers (a calendar event, commits): `source` says which.
        case uncovered
    }
    public enum State: String, Codable, Sendable { case pending, accepted, dismissed }

    public var id: UUID
    public var kind: Kind
    /// The source whose events an uncovered suggestion rests on.
    public var source: SourceID?
    /// Identifies what was observed, so a dismissed suggestion is never proposed again.
    public var key: String
    public var start: Date
    public var end: Date
    public var projectId: UUID?
    public var title: String
    public var detail: String
    public var state: State
    public var createdAt: Date

    public init(
        kind: Kind, source: SourceID? = nil, key: String, start: Date, end: Date, projectId: UUID? = nil,
        title: String, detail: String = ""
    ) {
        id = UUID()
        self.kind = kind
        self.source = source
        self.key = key
        self.start = start
        self.end = end
        self.projectId = projectId
        self.title = title
        self.detail = detail
        state = .pending
        createdAt = .now
    }

    public var interval: DateInterval { DateInterval(start: start, end: max(end, start)) }
}

/// A line of "what was observed", listed in Settings and clearable: that a source read something and how
/// much, never what.
public struct ObservedActivity: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64?
    public var source: SourceID
    public var at: Date
    public var summary: String

    public init(source: SourceID, at: Date = .now, summary: String) {
        self.source = source
        self.at = at
        self.summary = summary
    }
}

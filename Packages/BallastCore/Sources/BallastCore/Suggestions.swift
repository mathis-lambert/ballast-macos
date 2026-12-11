import Foundation
import GRDB

/// Where a suggestion comes from. Each source is opt-in on its own, and everything stays on this Mac: only a
/// suggestion the user accepts becomes a session on the server.
public enum ActivitySource: String, Codable, Sendable, CaseIterable, Identifiable {
    /// No input for a while, the screen locked or the Mac asleep, while the timer runs.
    case idle
    /// A timer that has run unusually long or across the night.
    case longTimer
    /// Calendar events (EventKit) with no session at their time.
    case calendar
    /// Commits in repositories mapped to projects, with no session at their time.
    case commits
    public var id: Self { self }
}

public struct Suggestion: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public enum State: String, Codable, Sendable { case pending, accepted, dismissed }
    public var id: UUID
    public var source: ActivitySource
    /// Identifies what was observed, so a dismissed suggestion is never proposed again.
    public var key: String
    public var start: Date
    public var end: Date
    public var projectId: UUID?
    public var title: String
    public var detail: String
    public var state: State
    public var createdAt: Date

    public static let databaseTableName = "suggestion"

    public init(
        source: ActivitySource, key: String, start: Date, end: Date, projectId: UUID? = nil, title: String,
        detail: String
    ) {
        id = UUID()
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

/// A line of "what was observed", listed in Settings and clearable. Never content: no window titles, no
/// keystrokes, no URLs; only that a source looked and what it found in summary.
public struct ObservedActivity: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public var id: Int64?
    public var source: ActivitySource
    public var at: Date
    public var summary: String
    public static let databaseTableName = "observation"
    public init(source: ActivitySource, at: Date = .now, summary: String) {
        self.source = source
        self.at = at
        self.summary = summary
    }
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

extension LocalStore {
    /// Adds a suggestion unless the same thing was already proposed (pending, accepted or dismissed).
    @discardableResult
    public func propose(_ suggestion: Suggestion) throws -> Bool {
        try db.write { db in
            guard try Suggestion.filter(Column("key") == suggestion.key).fetchCount(db) == 0 else { return false }
            try suggestion.insert(db)
            return true
        }
    }

    public func pendingSuggestions() throws -> [Suggestion] {
        try db.read { try Suggestion.filter(Column("state") == "pending").order(Column("start").desc).fetchAll($0) }
    }

    public func settle(_ id: UUID, as state: Suggestion.State) throws {
        _ = try db.write { db in try Suggestion.filter(key: id).updateAll(db, Column("state").set(to: state.rawValue)) }
    }

    public func observe(_ observation: ObservedActivity) throws {
        try db.write { db in
            var observation = observation
            try observation.insert(db)
            // A rolling log: the last 500 lines.
            try db.execute(
                sql: "DELETE FROM observation WHERE id NOT IN (SELECT id FROM observation ORDER BY id DESC LIMIT 500)")
        }
    }

    public func observations() throws -> [ObservedActivity] {
        try db.read { try ObservedActivity.order(Column("id").desc).fetchAll($0) }
    }

    /// Clears the observed log and every suggestion not accepted (one source, or all).
    public func clearActivity(_ source: ActivitySource? = nil) throws {
        try db.write { db in
            if let source {
                try ObservedActivity.filter(Column("source") == source.rawValue).deleteAll(db)
                try Suggestion.filter(Column("source") == source.rawValue && Column("state") != "accepted").deleteAll(
                    db)
            } else {
                try ObservedActivity.deleteAll(db)
                try Suggestion.filter(Column("state") != "accepted").deleteAll(db)
            }
        }
    }
}

/// The pure rules behind suggestions.
public enum Detect {
    /// Parts of `interval` that no session covers, at least `minimum` long.
    public static func uncovered(
        _ interval: DateInterval, by entries: [TimeEntry], minimum: TimeInterval = 15 * 60, now: Date = .now
    )
        -> [DateInterval]
    {
        var pieces = [interval]
        for entry in entries where entry.deletedAt == nil {
            let covered = DateInterval(start: entry.startedAt, end: max(entry.startedAt, entry.endedAt ?? now))
            pieces = pieces.flatMap { piece -> [DateInterval] in
                guard piece.intersects(covered), let overlap = piece.intersection(with: covered), overlap.duration > 0
                else {
                    return [piece]
                }
                var rest: [DateInterval] = []
                if overlap.start > piece.start { rest.append(DateInterval(start: piece.start, end: overlap.start)) }
                if overlap.end < piece.end { rest.append(DateInterval(start: overlap.end, end: piece.end)) }
                return rest
            }
        }
        return pieces.filter { $0.duration >= minimum }
    }

    public struct Commit: Sendable, Hashable {
        public var hash: String
        public var date: Date
        public var subject: String
        public init(hash: String, date: Date, subject: String) {
            self.hash = hash
            self.date = date
            self.subject = subject
        }
    }

    /// Groups commits into work sessions: commits less than `gap` apart are one session, which starts `lead`
    /// before its first commit (the work that led to it) and ends at its last.
    public static func sessions(
        from commits: [Commit], gap: TimeInterval = 90 * 60, lead: TimeInterval = 30 * 60
    ) -> [(interval: DateInterval, commits: [Commit])] {
        let sorted = commits.sorted { $0.date < $1.date }
        var groups: [[Commit]] = []
        for commit in sorted {
            if let last = groups.last?.last, commit.date.timeIntervalSince(last.date) <= gap {
                groups[groups.count - 1].append(commit)
            } else {
                groups.append([commit])
            }
        }
        return groups.map { group in
            (DateInterval(start: group.first!.date.addingTimeInterval(-lead), end: group.last!.date), group)
        }
    }

    /// Whether the running session deserves a question: it crossed the night (started on an earlier working
    /// day) or has run longer than both `floor` and twice the usual (median) session.
    public static func isUnusuallyLong(
        _ running: TimeEntry, history: [TimeEntry], day: WorkingDay, now: Date = .now, floor: TimeInterval = 4 * 3600
    ) -> Bool {
        guard running.isRunning else { return false }
        if day.day(of: running.startedAt) != day.day(of: now) { return true }
        let durations = history.filter { $0.endedAt != nil && $0.deletedAt == nil }.map { $0.seconds() }.sorted()
        let median = durations.isEmpty ? 0 : durations[durations.count / 2]
        return running.seconds(at: now) > max(floor, 2 * median)
    }
}

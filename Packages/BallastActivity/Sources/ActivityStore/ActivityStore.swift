import ActivityKit
import BallastCore
import Foundation
import GRDB

extension ActivityEvent: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "activityEvent"
}

extension Suggestion: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "suggestion"
}

extension ObservedActivity: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "observation"
}

/// Activity in the app's one database (`LocalStore`'s): raw events kept a few weeks at most, suggestions to
/// review, and the observed log. Nothing here is sent to the server.
public final class ActivityStore: Sendable {
    let db: DatabaseQueue

    public init(_ store: LocalStore) throws {
        db = store.db
        try Self.migrator.migrate(db)
    }

    /// Runs after `LocalStore`'s own migrations, on the same database.
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("activity-v1") { db in
            // A suggestion has a kind now; "source" names where events come from.
            try db.alter(table: "suggestion") { t in t.rename(column: "source", to: "kind") }
            try db.execute(sql: "UPDATE observation SET source = 'git' WHERE source = 'commits'")
            try db.create(table: "activityEvent") { t in
                t.primaryKey("id", .blob)
                t.column("source", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("start", .datetime).notNull().indexed()
                t.column("end", .datetime).notNull()
                t.column("app", .text)
                t.column("appName", .text)
                t.column("title", .text)
                t.column("url", .text)
                t.column("path", .text)
                t.column("hints", .jsonText).notNull()
                t.column("key", .text).unique()
            }
        }
        return migrator
    }

    // MARK: Events

    /// Stores events; one already seen (same key) is updated. Returns how many were new.
    @discardableResult
    public func record(_ events: [ActivityEvent]) throws -> Int {
        try db.write { db in
            var added = 0
            for event in events {
                if let key = event.key, var known = try ActivityEvent.filter(Column("key") == key).fetchOne(db) {
                    known.start = event.start
                    known.end = event.end
                    known.title = event.title
                    try known.update(db)
                } else {
                    try event.insert(db)
                    added += 1
                }
            }
            return added
        }
    }

    /// Events that overlap `interval`, oldest first.
    public func events(in interval: DateInterval, kinds: Set<ActivityEvent.Kind>? = nil) throws -> [ActivityEvent] {
        try db.read { db in
            var request = ActivityEvent.filter(Column("start") < interval.end && Column("end") >= interval.start)
            if let kinds { request = request.filter(kinds.map(\.rawValue).contains(Column("kind"))) }
            return try request.order(Column("start")).fetchAll(db)
        }
    }

    /// The last events recorded, newest first.
    public func latestEvents(limit: Int) throws -> [ActivityEvent] {
        try db.read { try ActivityEvent.order(Column("start").desc).limit(limit).fetchAll($0) }
    }

    /// When something last happened inside `folder`.
    public func lastActivity(in folder: WorkFolder) throws -> Date? {
        try db.read { db in
            let root = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
            let escaped = root.replacing("\\", with: "\\\\").replacing("%", with: "\\%").replacing("_", with: "\\_")
            return try Date.fetchOne(
                db, sql: #"SELECT MAX("end") FROM activityEvent WHERE path = ? OR path LIKE ? ESCAPE '\'"#,
                arguments: [folder.path, escaped + "%"])
        }
    }

    /// Forgets raw events that ended before `date` (retention).
    public func purge(before date: Date) throws {
        _ = try db.write { db in try ActivityEvent.filter(Column("end") < date).deleteAll(db) }
    }

    // MARK: Suggestions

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
        try db.read {
            try Suggestion.filter(Column("state") == Suggestion.State.pending.rawValue).order(Column("start").desc)
                .fetchAll($0)
        }
    }

    public func settle(_ id: UUID, as state: Suggestion.State) throws {
        _ = try db.write { db in try Suggestion.filter(key: id).updateAll(db, Column("state").set(to: state.rawValue)) }
    }

    // MARK: Observed log

    public func observe(_ observation: ObservedActivity) throws {
        try db.write { db in
            try observation.insert(db)
            // A rolling log: the last 500 lines.
            try db.execute(
                sql: "DELETE FROM observation WHERE id NOT IN (SELECT id FROM observation ORDER BY id DESC LIMIT 500)")
        }
    }

    public func observations() throws -> [ObservedActivity] {
        try db.read { try ObservedActivity.order(Column("id").desc).fetchAll($0) }
    }

    /// Forgets every raw event, the observed log and every suggestion not accepted.
    public func clear() throws {
        try db.write { db in
            try ActivityEvent.deleteAll(db)
            try ObservedActivity.deleteAll(db)
            try Suggestion.filter(Column("state") != Suggestion.State.accepted.rawValue).deleteAll(db)
        }
    }
}

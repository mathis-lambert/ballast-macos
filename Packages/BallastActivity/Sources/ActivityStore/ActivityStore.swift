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
///
/// The `suggestion` and `observation` tables were created by `LocalStore`'s first migration ("v1", already
/// shipped, so it can't be rewritten); from "activity-v1" on, they belong to this store and only its migrations
/// change them. `LocalStore` doesn't read or write them.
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
            // A suggestion has a kind (idle, long timer, uncovered work) and the source it rests on.
            try db.alter(table: "suggestion") { t in
                t.rename(column: "source", to: "kind")
                t.add(column: "source", .text)
            }
            try db.execute(
                sql: """
                    UPDATE suggestion SET source = 'calendar', kind = 'uncovered' WHERE kind = 'calendar';
                    UPDATE suggestion SET source = 'git', kind = 'uncovered' WHERE kind = 'commits';
                    UPDATE observation SET source = 'git' WHERE source = 'commits';
                    """)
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
                t.column("path", .text).indexed()
                t.column("hints", .jsonText).notNull()
                t.column("key", .text).unique()
                t.column("occurrence", .jsonText)
            }
        }
        // What the agents did, read by kind and overlap every few minutes.
        migrator.registerMigration("activity-v2") { db in
            try db.create(index: "activityEvent_on_kind_end", on: "activityEvent", columns: ["kind", "end"])
        }
        return migrator
    }

    // MARK: Events

    /// Stores events in one transaction; one already seen (same key) is updated, only when it changed.
    public func record(_ events: [ActivityEvent]) throws {
        guard !events.isEmpty else { return }
        try db.write { db in
            for event in events {
                guard event.key != nil else {
                    try event.insert(db)
                    continue
                }
                // Seen again: only its times and title may have moved, and nothing is written when they didn't.
                let values = try event.databaseDictionary
                let columns = values.keys.sorted()
                let names = columns.map { "\"\($0)\"" }.joined(separator: ", ")
                let marks = Array(repeating: "?", count: columns.count).joined(separator: ", ")
                try db.execute(
                    sql: """
                        INSERT INTO activityEvent (\(names)) VALUES (\(marks))
                        ON CONFLICT(key) DO UPDATE SET start = excluded.start, "end" = excluded."end",
                            title = excluded.title
                        WHERE start IS NOT excluded.start OR "end" IS NOT excluded."end"
                            OR title IS NOT excluded.title
                        """,
                    arguments: StatementArguments(columns.map { values[$0]! }))
            }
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

    /// When something last happened inside each folder, by path: a range on the indexed path per folder, in one
    /// read.
    public func lastActivity(in folders: [WorkFolder]) throws -> [String: Date] {
        try db.read { db in
            var dates: [String: Date] = [:]
            for folder in folders {
                // Everything under "root/" sorts between "root/" and "root0" ("0" follows "/").
                let upper = String(folder.root.dropLast()) + "0"
                dates[folder.path] = try Date.fetchOne(
                    db,
                    sql: #"SELECT MAX("end") FROM activityEvent WHERE path = ? OR (path >= ? AND path < ?)"#,
                    arguments: [folder.path, folder.root, upper])
            }
            return dates
        }
    }

    /// Forgets raw events that ended before `date` (retention).
    public func purge(before date: Date) throws {
        _ = try db.write { db in try ActivityEvent.filter(Column("end") < date).deleteAll(db) }
    }

    // MARK: Suggestions

    /// Adds the suggestions not already proposed (pending, accepted or dismissed), in one transaction. Returns
    /// how many were new.
    @discardableResult
    public func propose(_ suggestions: [Suggestion]) throws -> Int {
        guard !suggestions.isEmpty else { return 0 }
        return try db.write { try Self.add(suggestions, $0) }
    }

    /// Makes the uncovered work waiting for review what `found` says: `propose`s it, and withdraws what `sources`
    /// proposed since `start` that is no longer there (a session covers it now, or a later commit moved its end).
    /// Returns whether anything changed.
    public func reviewed(_ found: [Suggestion], sources: Set<SourceID>, since start: Date) throws -> Bool {
        try db.write { db in
            let gone = try Suggestion.filter(Column("state") == Suggestion.State.pending.rawValue)
                .filter(Column("kind") == Suggestion.Kind.uncovered.rawValue && Column("start") >= start)
                .filter(sources.map(\.rawValue).contains(Column("source")))
                .filter(!found.map(\.key).contains(Column("key"))).deleteAll(db)
            return try Self.add(found, db) + gone > 0
        }
    }

    private static func add(_ suggestions: [Suggestion], _ db: Database) throws -> Int {
        var added = 0
        for suggestion in suggestions
        where try Suggestion.filter(Column("key") == suggestion.key).fetchCount(db) == 0 {
            try suggestion.insert(db)
            added += 1
        }
        return added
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

    /// Appends lines to the observed log in one transaction, and keeps its last 500.
    public func observe(_ lines: [ObservedActivity]) throws {
        guard !lines.isEmpty else { return }
        try db.write { db in
            for line in lines { try line.insert(db) }
            try db.execute(
                sql: "DELETE FROM observation WHERE id NOT IN (SELECT id FROM observation ORDER BY id DESC LIMIT 500)")
        }
    }

    /// The newest lines of the observed log.
    public func observations(limit: Int = 30) throws -> [ObservedActivity] {
        try db.read { try ObservedActivity.order(Column("id").desc).limit(limit).fetchAll($0) }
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

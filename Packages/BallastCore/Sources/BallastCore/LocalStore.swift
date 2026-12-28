import Foundation
import GRDB

/// One write waiting for the server, in the order it was made.
public struct OutboxOp: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public enum Kind: String, Codable, Sendable { case put, delete }
    public var id: Int64?
    public var entryId: UUID
    public var kind: Kind
    /// The fields to write (`put` only).
    public var payload: EntryInput?
    /// The server version this edit was based on; 0 when the session never reached the server.
    public var baseVersion: Int
    /// When the user made the edit: "latest edit wins" compares it with the server's `updatedAt`.
    public var editedAt: Date
    public var attempts: Int = 0
    public var lastError: String?

    public static let databaseTableName = "outbox"
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

/// A version of a session that another edit replaced, kept so it can be restored in one click.
public struct Overwritten: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public enum Reason: String, Codable, Sendable {
        /// Another device edited the session later: its edit won, this Mac's version is kept.
        case newerElsewhere
        /// This Mac's edit was later: it replaced the server's version, which is kept.
        case replacedByThisMac
        /// The session is held by a statement handed off: the server's version stands.
        case frozen
        /// Deleted on another device.
        case deletedElsewhere
        /// The server refused the edit (archived project, a session in the future…).
        case refused
    }
    public var id: Int64?
    public var entryId: UUID
    public var snapshot: TimeEntry
    public var reason: Reason
    public var message: String?
    public var replacedAt: Date
    public var dismissed: Bool = false

    public static let databaseTableName = "overwritten"
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

extension TimeEntry: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "entry"
}

extension Project: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "project"
}

extension Client: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "client"
}

extension Statement: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "statement"
}

extension Unbilled: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "unbilled"
}

/// The local SQLite mirror of the server's projects and sessions and the outbox of writes not yet sent. Its
/// database also holds activity (`ActivityStore`, in BallastActivity, with migrations of its own). Every user
/// edit changes the mirror and queues its operation in one transaction, so a crash can't lose one without the
/// other.
public final class LocalStore: Sendable {
    public let db: DatabaseQueue

    /// `path` nil: in memory (tests, previews).
    public init(path: String? = nil) throws {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        // Write-ahead logging: activity is written all day, and a commit then appends instead of rewriting pages.
        // One connection (a queue), so nothing else changes; an in-memory database ignores it.
        configuration.prepareDatabase { db in
            if !db.configuration.readonly { try db.execute(sql: "PRAGMA journal_mode = WAL") }
        }
        db =
            try path.map { try DatabaseQueue(path: $0, configuration: configuration) }
            ?? DatabaseQueue(configuration: configuration)
        try Self.migrator.migrate(db)
    }

    public static func defaultPath() throws -> String {
        let folder = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appending(path: "Ballast", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "ballast.sqlite").path
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "meta") { t in
                t.primaryKey("key", .text)
                t.column("value", .blob).notNull()
            }
            try db.create(table: "client") { t in
                t.primaryKey("id", .blob)
                t.column("legalName", .text).notNull()
                t.column("displayName", .text)
                t.column("currency", .text).notNull()
            }
            try db.create(table: "project") { t in
                t.primaryKey("id", .blob)
                t.column("clientId", .blob).notNull()
                t.column("name", .text).notNull()
                t.column("color", .text).notNull()
                t.column("billable", .boolean).notNull()
                t.column("hourlyRate", .text)
                t.column("currency", .text)
                t.column("archivedAt", .datetime)
                t.column("seq", .integer).notNull()
            }
            try db.create(table: "entry") { t in
                t.primaryKey("id", .blob)
                t.column("projectId", .blob).notNull()
                t.column("title", .text).notNull()
                t.column("startedAt", .datetime).notNull().indexed()
                t.column("endedAt", .datetime)
                t.column("billable", .boolean).notNull()
                t.column("hourlyRate", .text).notNull()
                t.column("currency", .text).notNull()
                t.column("invoiceId", .blob)
                t.column("version", .integer).notNull()
                t.column("seq", .integer).notNull()
                t.column("deletedAt", .datetime)
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(table: "outbox") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("entryId", .blob).notNull().indexed()
                t.column("kind", .text).notNull()
                t.column("payload", .jsonText)
                t.column("baseVersion", .integer).notNull()
                t.column("editedAt", .datetime).notNull()
                t.column("attempts", .integer).notNull().defaults(to: 0)
                t.column("lastError", .text)
            }
            try db.create(table: "overwritten") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("entryId", .blob).notNull()
                t.column("snapshot", .jsonText).notNull()
                t.column("reason", .text).notNull()
                t.column("message", .text)
                t.column("replacedAt", .datetime).notNull()
                t.column("dismissed", .boolean).notNull().defaults(to: false)
            }
            try db.create(table: "suggestion") { t in
                t.primaryKey("id", .blob)
                t.column("source", .text).notNull()
                t.column("key", .text).notNull().unique()
                t.column("start", .datetime).notNull()
                t.column("end", .datetime).notNull()
                t.column("projectId", .blob)
                t.column("title", .text).notNull()
                t.column("detail", .text).notNull()
                t.column("state", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "observation") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("source", .text).notNull()
                t.column("at", .datetime).notNull()
                t.column("summary", .text).notNull()
            }
        }
        migrator.registerMigration("v2") { db in
            try db.alter(table: "client") { t in t.add(column: "language", .text) }
        }
        // Statements replace invoices: a session is held by a statement, and is your work or an agent's. Clients
        // have one name. Replaced versions saved before have no kind and can't be restored any more: dropped.
        migrator.registerMigration("v3") { db in
            try db.execute(sql: "UPDATE client SET legalName = COALESCE(NULLIF(displayName, ''), legalName)")
            try db.alter(table: "client") { t in
                t.rename(column: "legalName", to: "name")
                t.drop(column: "displayName")
            }
            try db.alter(table: "entry") { t in
                t.rename(column: "invoiceId", to: "statementId")
                t.add(column: "kind", .text).notNull().defaults(to: "work")
            }
            try db.execute(sql: "DELETE FROM overwritten")
            try db.create(table: "statement") { t in
                t.primaryKey("id", .blob)
                t.column("clientId", .blob).notNull()
                t.column("clientName", .text)
                t.column("periodFrom", .text).notNull()
                t.column("periodTo", .text).notNull()
                t.column("state", .text).notNull()
                t.column("title", .text).notNull()
                t.column("total", .text).notNull()
                t.column("currency", .text).notNull()
                t.column("externalNumber", .text)
            }
            try db.create(table: "unbilled") { t in
                t.primaryKey("clientId", .blob)
                t.column("clientName", .text).notNull()
                t.column("hours", .text).notNull()
                t.column("sessions", .integer).notNull()
                t.column("from", .text).notNull()
                t.column("to", .text).notNull()
            }
        }
        // Ballast holds no prices any more: the billing tool's articles price the statements' quantities.
        migrator.registerMigration("v4") { db in
            try db.alter(table: "client") { t in t.drop(column: "currency") }
            try db.alter(table: "project") { t in
                t.drop(column: "hourlyRate")
                t.drop(column: "currency")
            }
            try db.alter(table: "entry") { t in
                t.drop(column: "hourlyRate")
                t.drop(column: "currency")
            }
            try db.alter(table: "statement") { t in
                t.drop(column: "total")
                t.drop(column: "currency")
            }
        }
        // The agent sessions this Mac recorded from its own activity: the only ones it may change or delete. Those
        // an agent logged itself (MCP) or another Mac recorded are only counted as covered.
        migrator.registerMigration("v5") { db in
            try db.create(table: "agentEntry") { t in
                t.primaryKey("entryId", .blob)
            }
        }
        // Agent time you settled yourself (the session was deleted or changed): never recorded again from activity.
        migrator.registerMigration("v6") { db in
            try db.create(table: "agentSettled") { t in
                t.column("start", .datetime).notNull()
                t.column("end", .datetime).notNull()
            }
        }
        return migrator
    }

    // MARK: Meta

    public func meta<T: Codable>(_ key: String, as type: T.Type = T.self) -> T? {
        try? db.read { db in
            try Data.fetchOne(db, sql: "SELECT value FROM meta WHERE key = ?", arguments: [key])
        }.flatMap { try? JSONDecoder.ballast.decode(T.self, from: $0) }
    }

    public func setMeta<T: Codable>(_ key: String, _ value: T?) throws {
        try db.write { db in try Self.setMeta(db, key, value) }
    }

    static func setMeta<T: Codable>(_ db: Database, _ key: String, _ value: T?) throws {
        if let value {
            try db.execute(
                sql: "INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)",
                arguments: [key, try JSONEncoder.ballast.encode(value)])
        } else {
            try db.execute(sql: "DELETE FROM meta WHERE key = ?", arguments: [key])
        }
    }

    public var cursor: Int64 { meta("cursor") ?? 0 }

    // MARK: Reads

    public func clients() throws -> [Client] { try db.read { try Client.order(Column("name")).fetchAll($0) } }
    public func projects() throws -> [Project] { try db.read { try Project.order(Column("name")).fetchAll($0) } }

    public func entry(_ id: UUID) throws -> TimeEntry? { try db.read { try TimeEntry.fetchOne($0, key: id) } }

    /// Live sessions of `kind` (your own work unless asked) started in `interval`, oldest first.
    public func entries(in interval: DateInterval, kind: EntryKind = .work) throws -> [TimeEntry] {
        try db.read { db in
            try TimeEntry.filter(Column("deletedAt") == nil && Column("kind") == kind.rawValue)
                .filter(Column("startedAt") >= interval.start && Column("startedAt") < interval.end)
                .order(Column("startedAt")).fetchAll(db)
        }
    }

    /// Live sessions of `kind` that overlap `interval` (running ones included), oldest first: a session that started
    /// before the interval and runs into it counts.
    public func entries(overlapping interval: DateInterval, kind: EntryKind = .work) throws -> [TimeEntry] {
        try db.read { db in
            try TimeEntry.filter(Column("deletedAt") == nil && Column("kind") == kind.rawValue)
                .filter(Column("startedAt") < interval.end)
                .filter(Column("endedAt") == nil || Column("endedAt") > interval.start)
                .order(Column("startedAt")).fetchAll(db)
        }
    }

    /// The agent sessions this Mac recorded (`recordAgentTime`).
    public func agentEntriesRecordedHere() throws -> Set<UUID> {
        try db.read { db in Set(try UUID.fetchAll(db, sql: "SELECT entryId FROM agentEntry")) }
    }

    /// The agent time you settled yourself, by deleting or changing the session recorded for it.
    public func agentTimeSettled() throws -> [DateInterval] {
        try db.read { db in
            try Row.fetchAll(db, sql: "SELECT start, \"end\" FROM agentSettled").map {
                DateInterval(start: $0["start"], end: $0["end"])
            }
        }
    }

    /// The last `limit` live sessions of your own work, most recent first.
    public func recentEntries(limit: Int) throws -> [TimeEntry] {
        try db.read {
            try TimeEntry.filter(Column("deletedAt") == nil && Column("kind") == EntryKind.work.rawValue).order(
                Column("startedAt").desc
            ).limit(limit).fetchAll($0)
        }
    }

    /// Your running sessions, the latest start first. An agent's runs beside them and is never your timer.
    private static func runningWork() -> QueryInterfaceRequest<TimeEntry> {
        TimeEntry.filter(Column("deletedAt") == nil && Column("endedAt") == nil)
            .filter(Column("kind") == EntryKind.work.rawValue).order(Column("startedAt").desc)
    }

    /// The running session. Should two be running (another device's arrived before this Mac's switch reached the
    /// server), the later start is the one shown: it is the one the server will keep running.
    public func running() throws -> TimeEntry? {
        try db.read { try Self.runningWork().fetchOne($0) }
    }

    public func outbox() throws -> [OutboxOp] { try db.read { try OutboxOp.order(Column("id")).fetchAll($0) } }
    public func pendingCount() throws -> Int { try db.read { try OutboxOp.fetchCount($0) } }

    public func overwritten() throws -> [Overwritten] {
        try db.read {
            try Overwritten.filter(Column("dismissed") == false).order(Column("replacedAt").desc).fetchAll($0)
        }
    }

    // MARK: User edits (mirror + outbox, one transaction)

    /// Starts a session at `at`; those running since earlier stop at the same instant. Billable as its project is.
    @discardableResult
    public func start(projectId: UUID, title: String, at: Date = .now, id: UUID = UUID()) throws -> TimeEntry {
        try db.write { db in
            for var running in try Self.runningWork().fetchAll(db) where running.startedAt < at {
                running.endedAt = at
                try Self.edit(db, running, at: at)
            }
            return try Self.insertNew(
                db,
                TimeEntry(
                    id: id, projectId: projectId, title: title, startedAt: at,
                    billable: try Self.isBillable(db, projectId)), at: at)
        }
    }

    /// Stops the running session at `at` (no-op without one).
    @discardableResult
    public func stop(at: Date = .now) throws -> TimeEntry? {
        try db.write { db in
            var stopped: TimeEntry?
            for var running in try Self.runningWork().fetchAll(db) {
                running.endedAt = max(at, running.startedAt.addingTimeInterval(1))
                try Self.edit(db, running, at: at)
                stopped = stopped ?? running
            }
            return stopped
        }
    }

    /// Records any change to a session's fields (or a new finished session).
    public func save(_ entry: TimeEntry, at: Date = .now) throws {
        try db.write { db in
            try Self.settleAgentTime(db, entry.id, at: at)
            try Self.save(db, entry, at: at)
        }
    }

    public func delete(_ id: UUID, at: Date = .now) throws {
        try db.write { db in
            try Self.settleAgentTime(db, id, at: at)
            try Self.delete(db, id, at: at)
        }
    }

    /// Takes `gap` (time away) out of your session that covers its start: it ends when the gap begins and, with
    /// `resume`, the rest goes on in a new session from the gap's end. The session may have been stopped since.
    public func takeOut(_ gap: DateInterval, resume: Bool, at: Date = .now) throws {
        try db.write { db in
            guard
                var entry = try TimeEntry.filter(Column("deletedAt") == nil && Column("statementId") == nil)
                    .filter(Column("kind") == EntryKind.work.rawValue && Column("startedAt") < gap.start)
                    .filter(Column("endedAt") == nil || Column("endedAt") > gap.start)
                    .order(Column("startedAt").desc).fetchOne(db)
            else { return }
            let end = entry.endedAt
            entry.endedAt = gap.start
            try Self.edit(db, entry, at: at)
            guard resume, end.map({ $0 > gap.end }) ?? true else { return }
            try Self.insertNew(
                db,
                TimeEntry(
                    projectId: entry.projectId, title: entry.title, startedAt: gap.end, endedAt: end,
                    billable: entry.billable), at: at)
        }
    }

    /// Writes the agent sessions worked out from this Mac's activity, like any edit, and marks the ones it saves as
    /// recorded here, in the same transaction.
    public func recordAgentTime(save: [TimeEntry], delete: [TimeEntry], at: Date = .now) throws {
        try db.write { db in
            for var entry in save {
                if try !TimeEntry.exists(db, key: entry.id) {
                    entry.billable = try Self.isBillable(db, entry.projectId)
                }
                try Self.save(db, entry, at: at)
                try db.execute(sql: "INSERT OR IGNORE INTO agentEntry (entryId) VALUES (?)", arguments: [entry.id])
            }
            for entry in delete { try Self.delete(db, entry.id, at: at) }
        }
    }

    static func save(_ db: Database, _ entry: TimeEntry, at: Date) throws {
        if try TimeEntry.exists(db, key: entry.id) {
            try edit(db, entry, at: at)
        } else {
            try insertNew(db, entry, at: at)
        }
    }

    @discardableResult
    private static func insertNew(_ db: Database, _ entry: TimeEntry, at: Date) throws -> TimeEntry {
        var entry = entry
        entry.version = 0
        entry.updatedAt = at
        entry.title = TimeEntry.fittingTitle(entry.title)
        try entry.insert(db)
        try enqueue(db, entry, kind: .put, at: at)
        return entry
    }

    /// The project's default, as the server would apply it.
    private static func isBillable(_ db: Database, _ projectId: UUID) throws -> Bool {
        try Project.fetchOne(db, key: projectId)?.billable ?? true
    }

    /// An agent session recorded here that you (or another device) deleted or changed is yours from now on: its
    /// time counts as settled, so the activity it came from doesn't record it again.
    private static func settleAgentTime(_ db: Database, _ id: UUID, at: Date = .now) throws {
        try db.execute(sql: "DELETE FROM agentEntry WHERE entryId = ?", arguments: [id])
        guard db.changesCount > 0, let entry = try TimeEntry.fetchOne(db, key: id), let end = entry.endedAt,
            end > entry.startedAt
        else { return }
        try db.execute(
            sql: "INSERT INTO agentSettled (start, \"end\") VALUES (?, ?)", arguments: [entry.startedAt, end])
        // Agent time is worked out over two days: older rows have no use.
        try db.execute(
            sql: "DELETE FROM agentSettled WHERE \"end\" < ?", arguments: [at.addingTimeInterval(-30 * 86_400)])
    }

    static func delete(_ db: Database, _ id: UUID, at: Date) throws {
        guard var entry = try TimeEntry.fetchOne(db, key: id), entry.deletedAt == nil else { return }
        entry.deletedAt = at
        try entry.update(db)
        let sent = try OutboxOp.filter(Column("entryId") == id && Column("attempts") > 0).fetchCount(db) > 0
        if entry.version == 0 && !sent {
            // Never reached the server: forget it and whatever was queued for it.
            try OutboxOp.filter(Column("entryId") == id).deleteAll(db)
            try entry.delete(db)
        } else {
            try enqueue(db, entry, kind: .delete, at: at)
        }
    }

    /// Puts a replaced version back: as an edit of the session when it still exists, else as a new session.
    @discardableResult
    public func restore(_ record: Overwritten, at: Date = .now) throws -> TimeEntry {
        try db.write { db in
            var restored = record.snapshot
            if let current = try TimeEntry.fetchOne(db, key: restored.id), current.deletedAt == nil {
                restored.version = current.version
                restored.statementId = current.statementId
                try Self.edit(db, restored, at: at)
            } else {
                if let gone = try TimeEntry.fetchOne(db, key: restored.id) { try gone.delete(db) }
                restored = try Self.insertNew(
                    db,
                    TimeEntry(
                        projectId: restored.projectId, kind: restored.kind, title: restored.title,
                        startedAt: restored.startedAt, endedAt: restored.endedAt, billable: restored.billable), at: at)
            }
            var record = record
            record.dismissed = true
            try record.update(db)
            return restored
        }
    }

    public func dismiss(_ record: Overwritten) throws {
        _ = try db.write { db in
            try Overwritten.filter(key: record.id).updateAll(db, Column("dismissed").set(to: true))
        }
    }

    static func edit(_ db: Database, _ entry: TimeEntry, at: Date) throws {
        var entry = entry
        entry.updatedAt = at
        entry.title = TimeEntry.fittingTitle(entry.title)
        try entry.update(db)
        try enqueue(db, entry, kind: .put, at: at)
    }

    static func enqueue(_ db: Database, _ entry: TimeEntry, kind: OutboxOp.Kind, at: Date) throws {
        // The base is the version this Mac last had from the server; ops queued after one that is still waiting
        // share it, and are rebased when that one lands.
        let op = OutboxOp(
            entryId: entry.id, kind: kind, payload: kind == .put ? entry.input : nil, baseVersion: entry.version,
            editedAt: at)
        try op.insert(db)
    }

    // MARK: Sync bookkeeping

    /// The next operation to send, counted as attempted before it leaves: from then on the server may have it,
    /// even when its answer is lost.
    public func takeNextOp() throws -> OutboxOp? {
        try db.write { db in
            guard var op = try OutboxOp.order(Column("id")).fetchOne(db) else { return nil }
            op.attempts += 1
            try op.update(db)
            return op
        }
    }

    /// The server accepted `op` and answered with `server` (nil for a delete).
    public func complete(_ op: OutboxOp, server: TimeEntry?) throws {
        try db.write { db in
            try op.delete(db)
            if let server {
                try OutboxOp.filter(Column("entryId") == op.entryId)
                    .updateAll(db, Column("baseVersion").set(to: server.version))
                if try OutboxOp.filter(Column("entryId") == op.entryId).fetchCount(db) == 0 {
                    try server.save(db)
                } else if var local = try TimeEntry.fetchOne(db, key: op.entryId) {
                    // More edits are queued: keep the local fields, take the server's bookkeeping.
                    local.version = server.version
                    local.seq = server.seq
                    local.statementId = server.statementId
                    try local.update(db)
                }
            } else if try OutboxOp.filter(Column("entryId") == op.entryId).fetchCount(db) == 0 {
                try TimeEntry.deleteOne(db, key: op.entryId)
            }
        }
    }

    /// The edit stays but must be sent again from `version` (this Mac's edit won a conflict).
    public func rebase(_ entryId: UUID, to version: Int, keeping replaced: TimeEntry) throws {
        try db.write { db in
            try OutboxOp.filter(Column("entryId") == entryId).updateAll(db, Column("baseVersion").set(to: version))
            if var local = try TimeEntry.fetchOne(db, key: entryId) {
                local.version = version
                try local.update(db)
            }
            let record = Overwritten(
                entryId: entryId, snapshot: replaced, reason: .replacedByThisMac, replacedAt: .now)
            try record.insert(db)
        }
    }

    /// The server's version stands: every queued edit of the session is dropped and the local version kept for
    /// restore. `server` nil: the session no longer exists there.
    public func yield(_ entryId: UUID, to server: TimeEntry?, reason: Overwritten.Reason, message: String? = nil) throws
    {
        try db.write { db in
            try OutboxOp.filter(Column("entryId") == entryId).deleteAll(db)
            try Self.settleAgentTime(db, entryId)
            if var local = try TimeEntry.fetchOne(db, key: entryId) {
                local.deletedAt = nil
                if local.input != server?.input || server == nil {
                    let record = Overwritten(
                        entryId: entryId, snapshot: local, reason: reason, message: message, replacedAt: .now)
                    try record.insert(db)
                }
            }
            if let server, server.deletedAt == nil {
                try server.save(db)
            } else {
                try TimeEntry.deleteOne(db, key: entryId)
            }
        }
    }

    public func noteFailure(_ op: OutboxOp, _ message: String) throws {
        _ = try db.write { db in
            try OutboxOp.filter(key: op.id).updateAll(db, Column("lastError").set(to: message))
        }
    }

    /// Applies one page of the change feed. Sessions with queued edits keep their local state: the outbox
    /// settles them with the server first.
    public func apply(_ page: ChangePage) throws {
        try db.write { db in
            for project in page.projects { try project.save(db) }
            for entry in page.entries {
                if try OutboxOp.filter(Column("entryId") == entry.id).fetchCount(db) > 0 {
                    continue
                }
                if let local = try TimeEntry.fetchOne(db, key: entry.id),
                    entry.deletedAt != nil || local.input != entry.input
                {
                    try Self.settleAgentTime(db, entry.id)
                }
                if entry.deletedAt != nil {
                    try TimeEntry.deleteOne(db, key: entry.id)
                } else {
                    try entry.save(db)
                }
            }
            try Self.setMeta(db, "cursor", page.cursor)
        }
    }

    public func replaceClients(_ clients: [Client]) throws {
        try db.write { db in
            guard try Set(Client.fetchAll(db)) != Set(clients) else { return }
            try Client.deleteAll(db)
            for client in clients { try client.insert(db) }
        }
    }

    /// What the server last said about statements and time no statement holds yet (read-only here: the web app
    /// and agents prepare and hand them off).
    public func replaceBilling(statements: [Statement], unbilled: [Unbilled]) throws {
        try db.write { db in
            if try Set(Statement.fetchAll(db)) != Set(statements) {
                try Statement.deleteAll(db)
                for statement in statements { try statement.insert(db) }
            }
            if try Set(Unbilled.fetchAll(db)) != Set(unbilled) {
                try Unbilled.deleteAll(db)
                for row in unbilled { try row.insert(db) }
            }
        }
    }

    public func statements() throws -> [Statement] {
        try db.read { try Statement.order(Column("periodFrom").desc, Column("clientName")).fetchAll($0) }
    }

    public func unbilled() throws -> [Unbilled] {
        try db.read { try Unbilled.order(Column("clientName")).fetchAll($0) }
    }

    /// Forgets what came from a server, to read it again from the start: on another server or account, or when the
    /// server's data doesn't match the mirror (a new database). Writes not sent yet are never lost: the outbox stays,
    /// with the sessions it holds, and replaced versions stay too.
    public func resetMirror() throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM entry WHERE id NOT IN (SELECT entryId FROM outbox)")
            for table in ["project", "client", "statement", "unbilled"] {
                try db.execute(sql: "DELETE FROM \(table)")
            }
            try db.execute(sql: "DELETE FROM agentEntry WHERE entryId NOT IN (SELECT id FROM entry)")
            for key in ["cursor", "lastSync", "identity", "accountInfo"] { try Self.setMeta(db, key, String?.none) }
        }
    }
}

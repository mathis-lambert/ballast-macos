import Foundation

/// Settles the local mirror with the server: first replays the outbox in order, then pulls the change feed.
///
/// Conflicts are resolved per session, never per workspace:
/// - a session billed by an issued invoice always keeps the server's version;
/// - otherwise the latest edit wins (this Mac's `editedAt` against the server's `updatedAt`), and the version it
///   replaced is kept for one-click restore;
/// - two timers started offline on different devices resolve like a switch, on the server: the earlier one
///   stops when the later one started.
public actor SyncEngine {
    public struct Report: Sendable, Equatable {
        public var sent = 0
        public var received = 0
        public var conflicts = 0
        public var pending = 0
    }

    let store: LocalStore
    let api: BallastAPI
    private var running = false

    public init(store: LocalStore, api: BallastAPI) {
        self.store = store
        self.api = api
    }

    /// One full round. Throws `APIError.offline`/`.unavailable` when the server can't be reached (what was
    /// sent stays sent, the rest waits) and `.signedOut` when the tokens are gone.
    @discardableResult
    public func sync() async throws -> Report {
        guard !running else { return Report(pending: (try? store.pendingCount()) ?? 0) }
        running = true
        defer { running = false }
        var report = Report()
        try await push(&report)
        try await pull(&report)
        report.pending = try store.pendingCount()
        return report
    }

    /// Pulls only (cheap), for frequent polling when nothing is queued.
    public func pullOnly() async throws -> Report {
        var report = Report()
        try await pull(&report)
        return report
    }

    // MARK: Outbox

    func push(_ report: inout Report) async throws {
        // Each op is attempted at most a few times in one round, so a conflict loop can't spin.
        var guardrail = 0
        while let op = try store.nextOp() {
            guardrail += 1
            if guardrail > 1000 { break }
            do {
                switch op.kind {
                case .put:
                    let saved = try await api.put(op.entryId, op.payload!, ifMatch: op.baseVersion)
                    try store.complete(op, server: saved)
                case .delete:
                    try await api.delete(op.entryId, ifMatch: op.baseVersion)
                    try store.complete(op, server: nil)
                }
                report.sent += 1
            } catch APIError.conflict(let message) {
                report.conflicts += 1
                try await resolve(op, message: message)
            } catch APIError.rejected(let status, let message) {
                report.conflicts += 1
                // 404 on a write: deleted on another device. Anything else: refused for good.
                let server = try await api.entry(op.entryId)
                try store.yield(
                    op.entryId, to: server, reason: status == 404 || server == nil ? .deletedElsewhere : .refused,
                    message: message)
            } catch let error as APIError {
                try? store.noteFailure(op, String(describing: error))
                throw error
            }
        }
    }

    /// A 409: either a newer version on the server, or an integrity rule (a billed session) refusing it.
    func resolve(_ op: OutboxOp, message: String) async throws {
        guard let server = try await api.entry(op.entryId) else {
            try store.yield(op.entryId, to: nil, reason: .deletedElsewhere, message: message)
            return
        }
        if server.isBilled || server.version == op.baseVersion {
            // Same version yet refused: the integrity trigger. The billed version stands.
            try store.yield(op.entryId, to: server, reason: .frozen, message: message)
        } else if op.editedAt > server.updatedAt {
            // This Mac's edit is the latest: send it again on top of the server's version, keeping that one.
            try store.rebase(op.entryId, to: server.version, keeping: server)
        } else {
            try store.yield(op.entryId, to: server, reason: .newerElsewhere)
        }
    }

    // MARK: Change feed

    func pull(_ report: inout Report) async throws {
        var cursor = store.cursor
        for _ in 0..<200 {
            let page = try await api.changes(since: cursor)
            try store.apply(page)
            report.received += page.entries.count + page.projects.count
            cursor = page.cursor
            if !page.more { break }
        }
        if let clients = try? await api.clients() { try store.replaceClients(clients) }
        if let budgets = try? await api.budgets() { try store.setMeta("budgets", budgets) }
        try store.setMeta("lastSync", Date.now)
    }
}

import Foundation

/// Settles the local mirror with the server: first replays the outbox in order, then pulls the change feed.
///
/// Conflicts are resolved per session, never per workspace:
/// - a session held by a statement handed off always keeps the server's version;
/// - otherwise the latest edit wins (this Mac's `editedAt` against the server's `updatedAt`), and the version it
///   replaced is kept for one-click restore;
/// - two timers started offline on different devices resolve like a switch, on the server: the earlier one
///   stops when the later one started.
public actor SyncEngine {
    public struct Report: Sendable, Equatable {
        public var sent = 0
        public var conflicts = 0
        public var pending = 0
        /// Writes wait: the workspace is read-only (its plan ended). Queued writes are kept and sent once it's back.
        public var writesPaused = false
        /// The account as the server described it this round (nil: not read this round, or an older server).
        public var account: AccountInfo?
        /// The mirror held another server's or account's data and was read again from the start.
        public var resetMirror = false
    }

    /// How long writes wait after a 402 before they are tried again.
    public static let planRetry: TimeInterval = 30 * 60
    /// How often `GET /account` is read: it is cheap, but not needed every few seconds.
    static let accountEvery: TimeInterval = 60
    /// How often the mirror's projects are checked against the server's.
    static let verifyEvery: TimeInterval = 3600

    let store: LocalStore
    let api: BallastAPI
    let clock: @Sendable () -> Date
    private var running = false
    /// Since when writes wait (a 402, or the account says it is read-only), and why.
    private var pausedAt: Date?
    private var pausedByAccount = false
    /// Try the waiting writes at the next round, whatever the pause (the app became active).
    private var retryNow = false
    private var accountReadAt = Date.distantPast
    private var accountMissing = false
    private var verifiedAt = Date.distantPast

    public init(store: LocalStore, api: BallastAPI, clock: @escaping @Sendable () -> Date = { .now }) {
        self.store = store
        self.api = api
        self.clock = clock
    }

    public var writesPaused: Bool { pausedAt != nil }

    /// Sends the waiting writes at the next round even though access ended (the app became active).
    public func retryWrites() { if pausedAt != nil { retryNow = true } }

    /// One full round. Throws `APIError.offline`/`.unavailable` when the server can't be reached (what was
    /// sent stays sent, the rest waits) and `.signedOut` when the tokens are gone. A read-only workspace doesn't
    /// throw: reads go on, writes wait (`Report.writesPaused`).
    @discardableResult
    public func sync() async throws -> Report {
        guard !running else {
            return Report(pending: (try? store.pendingCount()) ?? 0, writesPaused: writesPaused)
        }
        running = true
        defer { running = false }
        var report = Report()
        try await readAccount(&report)
        try await verifyMirror(&report)
        if writesAreDue { try await push(&report) }
        try await pull(&report)
        report.pending = try store.pendingCount()
        report.writesPaused = writesPaused
        return report
    }

    // MARK: Account

    /// Reads the account (at most every minute; hourly from a server without it): another account or workspace
    /// resets the mirror, and a read-only workspace pauses writes up front.
    func readAccount(_ report: inout Report) async throws {
        let now = clock()
        let every = accountMissing ? 3600 : Self.accountEvery
        guard now.timeIntervalSince(accountReadAt) >= every || retryNow else { return }
        let info: AccountInfo?
        do {
            info = try await api.account()
        } catch APIError.rejected, APIError.invalidResponse {
            info = nil
        }
        try Task.checkCancellation()
        accountReadAt = now
        accountMissing = info == nil
        guard let info else { return }
        report.account = info
        if let known: String = store.meta("identity"), known != info.identity {
            try store.resetMirror()
            report.resetMirror = true
        }
        try store.setMeta("identity", info.identity)
        try store.setMeta("accountInfo", info)
        if !info.access.writable {
            if pausedAt == nil { pausedAt = now }
            pausedByAccount = true
        } else if pausedByAccount {
            // Access is back: send at once rather than at the next retry.
            pausedAt = nil
            pausedByAccount = false
        }
    }

    /// The server never deletes a project: one of the mirror's it doesn't know means another database or account
    /// (a new server at the same address, a workspace switched). The mirror is read again from the start; the
    /// outbox stays.
    func verifyMirror(_ report: inout Report) async throws {
        let now = clock()
        guard now.timeIntervalSince(verifiedAt) >= Self.verifyEvery else { return }
        let local = Set(try store.projects().map(\.id))
        if !local.isEmpty {
            guard let known = try? await api.projectIds() else { return }
            if !local.isSubset(of: known) {
                try store.resetMirror()
                report.resetMirror = true
            }
        }
        verifiedAt = now
    }

    // MARK: Outbox

    private var writesAreDue: Bool {
        guard let pausedAt else { return true }
        return retryNow || clock().timeIntervalSince(pausedAt) >= Self.planRetry
    }

    func push(_ report: inout Report) async throws {
        let retrying = pausedAt != nil
        retryNow = false
        // Each op is attempted at most a few times in one round, so a conflict loop can't spin.
        var guardrail = 0
        outbox: while let op = try store.takeNextOp() {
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
                if retrying {
                    pausedAt = nil
                    pausedByAccount = false
                }
            } catch APIError.planRequired(let message) {
                // The workspace is read-only: the write stays queued, and so does every later one.
                try? store.noteFailure(op, message.isEmpty ? "plan_required" : message)
                pausedAt = clock()
                break outbox
            } catch APIError.conflict(let message) {
                report.conflicts += 1
                try await resolve(op, message: message)
            } catch APIError.rejected(let status, let message) where status == 401 || status == 403 || status == 408 {
                // About the account or the request, not this session: keep it for later.
                try? store.noteFailure(op, message)
                break outbox
            } catch APIError.rejected(let status, let message) {
                report.conflicts += 1
                // 404 on a write: deleted on another device. Anything else: refused for good. Either way this Mac's
                // version is kept in replaced versions, to restore.
                let server = try await api.entry(op.entryId)
                let gone = op.baseVersion > 0 && (status == 404 || server == nil)
                try store.yield(op.entryId, to: server, reason: gone ? .deletedElsewhere : .refused, message: message)
            } catch let error as APIError {
                try? store.noteFailure(op, String(describing: error))
                throw error
            }
        }
    }

    /// A 409: either a newer version on the server, or an integrity rule (a session held by a statement) refusing it.
    func resolve(_ op: OutboxOp, message: String) async throws {
        guard let server = try await api.entry(op.entryId) else {
            try store.yield(op.entryId, to: nil, reason: .deletedElsewhere, message: message)
            return
        }
        if server.isHeld || server.version == op.baseVersion {
            // Same version yet refused: the integrity trigger. The held version stands.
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
            // Signed out meanwhile: the page is another account's now.
            try Task.checkCancellation()
            try store.apply(page)
            cursor = page.cursor
            if !page.more { break }
        }
        let clients = try? await api.clients()
        try Task.checkCancellation()
        if let clients { try store.replaceClients(clients) }
        // Statements are shown, never synced back: a failure here leaves the last ones in place.
        if let statements = try? await api.statements(), let unbilled = try? await api.unbilled() {
            try Task.checkCancellation()
            try store.replaceBilling(statements: statements, unbilled: unbilled)
        }
        try store.setMeta("lastSync", Date.now)
    }
}

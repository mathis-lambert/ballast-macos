import Foundation
import Testing

@testable import BallastCore

private let client = Client(id: UUID(), name: "Hybird Energy")
private let project = Project(id: UUID(), clientId: client.id, name: "Agent platform", seq: 1)

private func ago(_ seconds: TimeInterval) -> Date {
    Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 + seconds).rounded(.down))
}

/// A clock the test moves.
private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date.now
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
}

private func account(_ email: String = "jo@example.com", writable: Bool = true, kind: String = "paid") -> AccountInfo {
    AccountInfo(
        email: email, name: "Jo", workspace: "Jo's studio", access: .init(kind: kind, writable: writable))
}

private func setUp() throws -> (FakeServer, LocalStore, SyncEngine, Clock) {
    let server = FakeServer()
    server.projects = [project]
    server.clients = [client]
    server.seq = 1
    let store = try LocalStore()
    let clock = Clock()
    return (server, store, makeEngine(server, store: store, clock: { clock.now }), clock)
}

private func session(_ title: String = "review") -> TimeEntry {
    TimeEntry(projectId: project.id, title: title, startedAt: ago(-3600), endedAt: ago(-1800))
}

@Suite struct ReadOnlyWorkspaceTests {
    @Test func aWriteRefusedWith402StaysQueuedAndWritesWaitHalfAnHour() async throws {
        let (server, store, engine, clock) = try setUp()
        server.planEnded = true
        let entry = session()
        try store.save(entry)
        try store.save(session("standup"))

        let report = try await engine.sync()
        // Reads go on; the writes stay, in order, with why they wait.
        #expect(report.writesPaused)
        #expect(report.pending == 2)
        #expect(server.entries.isEmpty)
        #expect(try store.outbox().first?.lastError == "Your plan ended.")
        #expect(try store.entry(entry.id) != nil)
        #expect(try store.overwritten().isEmpty)
        #expect(try store.projects().map(\.id) == [project.id])

        // Writes are not tried again on every round…
        let puts = server.requests.filter { $0.hasPrefix("PUT") }.count
        clock.advance(10 * 60)
        try await engine.sync()
        #expect(server.requests.filter { $0.hasPrefix("PUT") }.count == puts)

        // …but after half an hour, and they land once access is back.
        server.planEnded = false
        clock.advance(21 * 60)
        let resumed = try await engine.sync()
        #expect(!resumed.writesPaused)
        #expect(resumed.pending == 0)
        #expect(server.entries.count == 2)
    }

    @Test func theAppBecomingActiveRetriesAtOnce() async throws {
        let (server, store, engine, _) = try setUp()
        server.planEnded = true
        try store.save(session())
        try await engine.sync()
        #expect(await engine.writesPaused)
        server.planEnded = false
        await engine.retryWrites()
        let report = try await engine.sync()
        #expect(report.pending == 0 && !report.writesPaused)
    }

    @Test func aReadOnlyAccountPausesWritesUpFrontAndResumesWhenWritable() async throws {
        let (server, store, engine, clock) = try setUp()
        server.account = account(writable: false, kind: "read_only")
        try store.save(session())
        let report = try await engine.sync()
        #expect(report.writesPaused && report.pending == 1)
        #expect(report.account?.access.kind == "read_only")
        #expect(!server.requests.contains { $0.hasPrefix("PUT") })
        #expect(store.meta("accountInfo", as: AccountInfo.self)?.access.writable == false)

        server.account = account(writable: true)
        clock.advance(61)
        let resumed = try await engine.sync()
        #expect(!resumed.writesPaused && resumed.pending == 0)
    }

    @Test func anOlderServerWithoutTheAccountEndpointStillSyncs() async throws {
        let (server, store, engine, clock) = try setUp()
        try store.save(session())
        let report = try await engine.sync()
        #expect(report.pending == 0 && report.account == nil && !report.writesPaused)
        // Asked again hourly, not every round.
        clock.advance(120)
        try await engine.sync()
        #expect(server.requests.filter { $0 == "GET account" }.count == 1)
    }
}

@Suite struct MirrorResetTests {
    @Test func anotherAccountResetsTheMirrorButKeepsUnsentEdits() async throws {
        let (server, store, engine, clock) = try setUp()
        server.account = account()
        let synced = session("synced")
        try store.save(synced)
        try await engine.sync()
        #expect(try store.entry(synced.id)?.version == 1)

        // Signed in to another workspace: its data, and an edit still waiting from before.
        server.reachable = false
        let waiting = session("waiting")
        try store.save(waiting)
        let other = Project(id: UUID(), clientId: client.id, name: "Other", seq: 50)
        server.entries = [:]
        server.projects = [other]
        server.account = account("sam@example.com")
        server.reachable = true
        clock.advance(61)
        let report = try await engine.sync()
        #expect(report.resetMirror)
        #expect(try store.entry(synced.id) == nil)
        #expect(try store.projects().map(\.id) == [other.id])
        // The waiting edit was kept and sent.
        #expect(server.entries[waiting.id]?.title == "waiting")
        #expect(try store.pendingCount() == 0)
    }

    @Test func aServerThatDoesNotKnowTheMirrorsProjectsResetsIt() async throws {
        let (_, store, engine, _) = try setUp()
        let synced = session("old server")
        try store.save(synced)
        try await engine.sync()
        #expect(try store.cursor > 0)

        // The same address, a brand-new database; an edit queued meanwhile.
        let fresh = FakeServer()
        let project2 = Project(id: UUID(), clientId: client.id, name: "New", seq: 1)
        fresh.projects = [project2]
        fresh.clients = [client]
        fresh.seq = 1
        var edited = try #require(try store.entry(synced.id))
        edited.title = "edited offline"
        try store.save(edited)
        let report = try await makeEngine(fresh, store: store).sync()
        #expect(report.resetMirror)
        #expect(try store.projects().map(\.id) == [project2.id])
        // The edit wasn't lost: it went to the new server (or would be kept as a replaced version if refused).
        let kept = try store.overwritten()
        #expect(fresh.entries[synced.id]?.title == "edited offline" || !kept.isEmpty)
        _ = engine
    }

    @Test func resettingTheMirrorKeepsTheOutboxAndItsSessions() throws {
        let store = try LocalStore()
        let sent = TimeEntry(projectId: project.id, startedAt: ago(-600), endedAt: ago(-300), version: 3, seq: 9)
        let waiting = session()
        try store.db.write { db in
            try project.insert(db)
            try sent.insert(db)
        }
        try store.save(waiting)
        try store.setMeta("cursor", Int64(42))
        try store.resetMirror()
        #expect(store.cursor == 0)
        #expect(try store.projects().isEmpty)
        #expect(try store.entry(sent.id) == nil)
        #expect(try store.entry(waiting.id) != nil)
        #expect(try store.pendingCount() == 1)
    }

    @Test func aSessionWithoutAKindIsYourWork() throws {
        let json = #"""
            {"id":"6f1b2b9e-8d0e-4a51-9d1f-6a6f2f0a1b2c","projectId":"0b3c4d5e-6f70-4a81-92a3-b4c5d6e7f809",
             "title":"review","startedAt":"2026-12-01T09:00:00.000Z","endedAt":null,"billable":true,
             "statementId":null,"version":1,"seq":3,"deletedAt":null,"updatedAt":"2026-12-01T09:00:00.000Z"}
            """#
        let entry = try JSONDecoder.ballast.decode(TimeEntry.self, from: Data(json.utf8))
        #expect(entry.kind == .work)
        let agent = json.replacingOccurrences(of: #""title""#, with: #""kind":"agent","title""#)
        #expect(try JSONDecoder.ballast.decode(TimeEntry.self, from: Data(agent.utf8)).kind == .agent)
    }

    @Test func theAccountDecodesInsideTheEnvelopeAndToleratesMissingFields() throws {
        let json = #"""
            {"data":{"email":"jo@example.com","name":"Jo","workspace":"Studio",
             "access":{"kind":"trial","writable":true,"endsAt":"2026-12-31T23:00:00.000Z","endingSoon":true}}}
            """#
        let info = try BallastAPI.unwrap(AccountInfo.self, from: Data(json.utf8))
        #expect(info.access.kind == "trial" && info.access.endingSoon && info.access.endsAt != nil)
        let bare = try BallastAPI.unwrap(AccountInfo.self, from: Data(#"{"data":{"email":"jo@example.com"}}"#.utf8))
        #expect(bare.access.writable && bare.workspace.isEmpty)
    }
}

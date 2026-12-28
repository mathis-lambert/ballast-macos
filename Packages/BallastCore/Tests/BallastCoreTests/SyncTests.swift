import Foundation
import Testing

@testable import BallastCore

private let client = Client(id: UUID(), name: "Hybird Energy")
private let project = Project(id: UUID(), clientId: client.id, name: "Agent platform", seq: 1)

/// Whole seconds: the wire carries milliseconds.
private func ago(_ seconds: TimeInterval) -> Date {
    Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 + seconds).rounded(.down))
}

private func setUp() throws -> (FakeServer, LocalStore, SyncEngine) {
    let server = FakeServer()
    server.projects = [project]
    server.clients = [client]
    server.seq = 1
    let store = try LocalStore()
    return (server, store, makeEngine(server, store: store))
}

@Suite struct SyncTests {
    @Test func offlineTimerReplaysInOrderWhenTheServerAnswers() async throws {
        let (server, store, engine) = try setUp()
        server.reachable = false
        let t0 = ago(-3600)
        let first = try store.start(projectId: project.id, title: "review", at: t0)
        let second = try store.start(projectId: project.id, title: "standup", at: t0.addingTimeInterval(600))
        try store.stop(at: t0.addingTimeInterval(1200))
        await #expect(throws: APIError.offline) { try await engine.sync() }
        #expect(try store.pendingCount() == 4)
        #expect(try store.running() == nil)

        server.reachable = true
        let report = try await engine.sync()
        #expect(report.pending == 0)
        #expect(server.entries[first.id]?.endedAt == t0.addingTimeInterval(600))
        #expect(server.entries[second.id]?.endedAt == t0.addingTimeInterval(1200))
        #expect(server.entries[second.id]?.title == "standup")
        // The mirror took the server's versions.
        #expect(try store.entry(first.id)?.version == server.entries[first.id]?.version)
        #expect(try store.entry(second.id)?.version == server.entries[second.id]?.version)
        #expect(try store.overwritten().isEmpty)
    }

    @Test func aLaterEditElsewhereWinsAndThisMacsVersionCanBeRestored() async throws {
        let (server, store, engine) = try setUp()
        let start = ago(-7200)
        var entry = try store.start(projectId: project.id, title: "draft", at: start)
        try store.stop(at: start.addingTimeInterval(1800))
        try await engine.sync()

        server.reachable = false
        entry = try store.entry(entry.id)!
        entry.title = "mac title"
        try store.save(entry, at: ago(-60))
        server.editElsewhere(entry.id, at: .now) { $0.title = "web title" }

        server.reachable = true
        let report = try await engine.sync()
        #expect(report.conflicts == 1)
        #expect(try store.entry(entry.id)?.title == "web title")
        let kept = try #require(try store.overwritten().first)
        #expect(kept.reason == .newerElsewhere)
        #expect(kept.snapshot.title == "mac title")

        try store.restore(kept)
        try await engine.sync()
        #expect(server.entries[entry.id]?.title == "mac title")
        #expect(try store.overwritten().isEmpty)
    }

    @Test func aLaterEditOnThisMacWinsAndKeepsTheServersVersion() async throws {
        let (server, store, engine) = try setUp()
        let start = ago(-7200)
        var entry = try store.start(projectId: project.id, title: "draft", at: start)
        try store.stop(at: start.addingTimeInterval(1800))
        try await engine.sync()

        server.editElsewhere(entry.id, at: ago(-120)) { $0.title = "web title" }
        entry = try store.entry(entry.id)!
        entry.title = "mac title"
        try store.save(entry, at: .now)
        try await engine.sync()
        #expect(server.entries[entry.id]?.title == "mac title")
        let kept = try #require(try store.overwritten().first)
        #expect(kept.reason == .replacedByThisMac)
        #expect(kept.snapshot.title == "web title")
    }

    @Test func aBilledSessionAlwaysKeepsTheServersVersion() async throws {
        let (server, store, engine) = try setUp()
        let start = ago(-7200)
        var entry = try store.start(projectId: project.id, title: "billed", at: start)
        try store.stop(at: start.addingTimeInterval(1800))
        try await engine.sync()
        server.frozen.insert(entry.id)

        entry = try store.entry(entry.id)!
        entry.title = "late edit"
        try store.save(entry, at: .now)
        try await engine.sync()
        #expect(server.entries[entry.id]?.title == "billed")
        #expect(try store.entry(entry.id)?.title == "billed")
        #expect(try store.overwritten().first?.reason == .frozen)
        #expect(try store.pendingCount() == 0)
    }

    @Test func twoTimersStartedOfflineResolveLikeASwitch() async throws {
        let (server, store, engine) = try setUp()
        let earlier = ago(-3600)
        let later = ago(-1800)
        // Another device started a timer later than this Mac, and synced first.
        let other = UUID()
        _ = try await makeEngine(server, store: try LocalStore()).api.put(
            other, EntryInput(projectId: project.id, title: "phone", startedAt: later, endedAt: nil), ifMatch: nil)

        let mine = try store.start(projectId: project.id, title: "mac", at: earlier)
        try await engine.sync()
        // The earlier one stopped when the later one started; the later one runs.
        #expect(server.entries[mine.id]?.endedAt == later)
        #expect(server.entries[other]?.endedAt == nil)
        #expect(try store.running()?.id == other)
    }

    @Test func theChangeFeedBringsOtherDevicesEditsButNotOverPendingOnes() async throws {
        let (server, store, engine) = try setUp()
        let start = ago(-7200)
        let a = try store.start(projectId: project.id, title: "a", at: start)
        let b = try store.start(projectId: project.id, title: "b", at: start.addingTimeInterval(600))
        try store.stop(at: start.addingTimeInterval(1200))
        try await engine.sync()

        server.editElsewhere(a.id, at: .now) { $0.title = "a from web" }
        server.editElsewhere(b.id, at: .now) { $0.deletedAt = .now }
        try await engine.sync()
        #expect(try store.entry(a.id)?.title == "a from web")
        #expect(try store.entry(b.id) == nil)
        #expect(try store.projects().map(\.name) == ["Agent platform"])
        #expect(try store.clients().first?.name == "Hybird Energy")
    }

    @Test func statementsComeDownWithTheFeedAndAnAgentSessionKeepsItsKind() async throws {
        let (server, store, engine) = try setUp()
        server.statements = [
            Statement(
                id: UUID(), clientId: client.id, clientName: client.name, periodFrom: "2026-11-01",
                periodTo: "2026-11-30", state: .handedOff)
        ]
        let start = ago(-3600)
        try store.save(
            TimeEntry(projectId: project.id, kind: .agent, title: "Claude Code", startedAt: start, endedAt: ago(-600)))
        try await engine.sync()
        #expect(try store.statements().map(\.state) == [.handedOff])
        #expect(server.entries.values.map(\.kind) == [.agent])
    }

    @Test func deletingASessionThatNeverReachedTheServerQueuesNothing() async throws {
        let (server, store, engine) = try setUp()
        server.reachable = false
        let entry = try store.start(projectId: project.id, title: "oops", at: ago(-60))
        try store.delete(entry.id)
        #expect(try store.pendingCount() == 0)
        server.reachable = true
        try await engine.sync()
        #expect(server.entries.isEmpty)
    }

    @Test func deletingASessionWhileItIsBeingSentDeletesItOnTheServerToo() async throws {
        let (server, store, engine) = try setUp()
        let entry = TimeEntry(projectId: project.id, title: "review", startedAt: ago(-3600), endedAt: ago(-1800))
        try store.save(entry)
        server.beforeAnswer = { try? store.delete(entry.id) }
        try await engine.sync()
        #expect(server.entries[entry.id]?.deletedAt != nil)
        #expect(try store.entry(entry.id) == nil)
        #expect(try store.pendingCount() == 0)
    }

    @Test func aProxys404LosesNothing() async throws {
        let (server, store, engine) = try setUp()
        let kept = TimeEntry(projectId: project.id, title: "review", startedAt: ago(-3600), endedAt: ago(-1800))
        let gone = TimeEntry(projectId: project.id, title: "standup", startedAt: ago(-7200), endedAt: ago(-5400))
        try store.save(kept)
        try store.save(gone)
        try await engine.sync()
        try store.save(TimeEntry(projectId: project.id, title: "new", startedAt: ago(-900), endedAt: ago(-600)))
        try store.delete(gone.id)
        server.restarting = true
        await #expect(throws: APIError.unavailable(status: 404)) { try await engine.sync() }
        #expect(try store.pendingCount() == 2)
        #expect(try store.overwritten().isEmpty)
        server.restarting = false
        #expect(try await engine.sync().pending == 0)
        #expect(server.entries[gone.id]?.deletedAt != nil)
        #expect(server.entries.count == 3)
    }

    @Test func aProjectThatIsNotBillableGivesSessionsThatAreNot() async throws {
        let (server, store, engine) = try setUp()
        server.projects = [Project(id: project.id, clientId: client.id, name: "Internal", billable: false, seq: 1)]
        try await engine.sync()
        let entry = try store.start(projectId: project.id, title: "", at: ago(-600))
        #expect(!entry.billable)
        try await engine.sync()
        #expect(server.entries[entry.id]?.billable == false)
    }
}

import Foundation
import Testing

@testable import BallastCore

private let project = Project(id: UUID(), clientId: UUID(), name: "Agent platform", seq: 1)

private func ago(_ seconds: TimeInterval) -> Date {
    Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 + seconds).rounded(.down))
}

@Suite struct AgentEntriesTests {
    @Test func agentTimeRecordedHereIsMarkedAndOverlapCountsBothSides() throws {
        let store = try LocalStore()
        let overnight = TimeEntry(
            projectId: project.id, kind: .agent, title: "Claude Code", startedAt: ago(-30 * 3600),
            endedAt: ago(-20 * 3600))
        let logged = TimeEntry(
            projectId: project.id, kind: .agent, title: "Logged by the agent", startedAt: ago(-3 * 3600),
            endedAt: ago(-2 * 3600))
        try store.recordAgentTime(save: [overnight], delete: [])
        try store.save(logged)
        #expect(try store.agentEntriesRecordedHere() == [overnight.id])
        // Started before the window, ended inside it: still found.
        let window = DateInterval(start: ago(-24 * 3600), end: .now)
        #expect(Set(try store.entries(overlapping: window, kind: .agent).map(\.id)) == [overnight.id, logged.id])
        #expect(try store.entries(in: window, kind: .agent).map(\.id) == [logged.id])
        // A deletion goes through the same transaction.
        try store.recordAgentTime(save: [], delete: [overnight])
        #expect(try store.entry(overnight.id) == nil)
    }
}

import BallastCore
import Foundation
import Testing

@testable import ActivityKit

private func span(_ from: Double, _ to: Double) -> DateInterval { DateInterval(start: at(from), end: at(to)) }

private func agent(_ from: Double, _ to: Double, _ name: String = "Claude Code") -> ActivityEvent {
    ActivityEvent(
        source: SourceID("agentSessions"), kind: .agent, start: at(from), end: at(to), appName: name, title: "x",
        path: hybird.path)
}

private func you(_ from: Double, _ to: Double) -> ActivityEvent {
    ActivityEvent(
        source: SourceID("agentSessions"), kind: .prompt, start: at(from), end: at(to), appName: "Claude Code",
        path: hybird.path)
}

@Suite struct AgentTimeTests {
    @Test func parallelSessionsCountEachMinuteOnce() {
        // Three sessions side by side for an hour: an hour, not three.
        let intervals = [span(0, 60), span(10, 50), span(30, 70)]
        #expect(AgentTime.union(intervals) == [span(0, 70)])
        #expect(AgentTime.total(intervals) == 70 * 60)
    }

    @Test func gapsBetweenSessionsStay() {
        #expect(AgentTime.union([span(30, 40), span(0, 10), span(10, 20)]) == [span(0, 20), span(30, 40)])
    }

    @Test func yourTimeIsTakenOutOfTheAgentsAlone() {
        let worked = [span(0, 60)]
        #expect(
            AgentTime.subtracting([span(-5, 5), span(20, 25), span(22, 30), span(55, 90)], from: worked) == [
                span(5, 20), span(30, 55),
            ])
        #expect(AgentTime.subtracting([], from: worked) == worked)
    }

    @Test func lanesPerAgentWithinTheDay() {
        let window = span(0, 24 * 60)
        let events = [
            agent(-30, 60), agent(30, 90), agent(100, 110, "Codex"), agent(200, 200.5, "Codex"), you(55, 65),
            focusAway(),
        ]
        let lanes = AgentTime.lanes(events, in: window)
        #expect(
            lanes == [
                AgentTime.Lane(agent: "Claude Code", worked: 90 * 60, alone: 80 * 60),
                AgentTime.Lane(agent: "Codex", worked: 10.5 * 60, alone: 10.5 * 60),
            ])
        // Under a minute: no lane.
        #expect(AgentTime.lanes([agent(0, 0.5)], in: window).isEmpty)
    }

    @Test func piecesPerProjectWithoutYourTimeAndOnlyOnceSettled() {
        let project = UUID()
        let events = [agent(0, 60), agent(30, 90, "Codex"), you(40, 45), agent(100, 101), agent(200, 260)]
        let pieces = AgentTime.pieces(
            events, in: span(0, 24 * 60), yours: [span(70, 80)], settled: at(150), project: { _ in project })
        // 40–45 you prompted, 70–80 you recorded work; 100–101 is too short; 200–260 may still grow.
        #expect(
            pieces == [
                AgentTime.Piece(projectId: project, interval: span(0, 40), agents: ["Claude Code", "Codex"]),
                AgentTime.Piece(projectId: project, interval: span(45, 70), agents: ["Claude Code", "Codex"]),
                AgentTime.Piece(projectId: project, interval: span(80, 90), agents: ["Codex"]),
            ])
        #expect(AgentTime.pieces(events, in: span(0, 300), yours: [], settled: at(300), project: { _ in nil }).isEmpty)
    }

    @Test func reconcileGrowsMergesAndNeverTouchesHeldOrUnseenSessions() {
        let project = UUID()
        func entry(_ from: Double, _ to: Double, held: Bool = false) -> TimeEntry {
            TimeEntry(
                projectId: project, kind: .agent, title: "Claude Code", startedAt: at(from), endedAt: at(to),
                statementId: held ? UUID() : nil, version: 1)
        }
        let grown = entry(0, 20)
        let absorbed = entry(25, 30)
        let held = entry(50, 60, held: true)
        let unseen = entry(300, 310)
        let piece = AgentTime.Piece(projectId: project, interval: span(0, 70), agents: ["Claude Code"])
        let plan = AgentTime.reconcile([piece], existing: [grown, absorbed, held, unseen])
        #expect(plan.delete.map(\.id) == [absorbed.id])
        // The held 50–60 stays as it is: the rest of the piece is 0–50 (the grown session) and 60–70 (new).
        #expect(plan.save.count == 2)
        #expect(plan.save[0].id == grown.id && plan.save[0].interval == span(0, 50))
        #expect(plan.save[1].kind == .agent && plan.save[1].version == 0 && plan.save[1].interval == span(60, 70))
        // Nothing changed: nothing to write.
        let settled = AgentTime.reconcile(
            [AgentTime.Piece(projectId: project, interval: span(0, 20), agents: ["Claude Code"])], existing: [grown])
        #expect(settled.save.isEmpty && settled.delete.isEmpty)
    }

    private func focusAway() -> ActivityEvent { focus(0, 120) }
}

@Suite struct AgentEventsInTheRulesTests {
    @Test func anAgentAloneProposesNothingButYourRequestDoes() {
        var harness = Harness()
        #expect(harness.feed(agent(0, 30)).isEmpty)
        let request = ActivityEvent(
            source: SourceID("agentSessions"), kind: .prompt, start: at(31), end: at(34), appName: "Claude Code",
            path: hybird.path)
        #expect(
            harness.feed(request) == [.start(StartProposal(target: .project(ellie), since: at(31), folder: "hybird"))])
    }

    @Test func activityReadLateProposesNothing() {
        var engine = ActivityEngine()
        let context = Harness().context
        #expect(engine.ingest(edit(0), context: context, now: at(60)).isEmpty)
        #expect(engine.span == nil)
    }

    @Test func theTimelineGivesTheAgentsSummaryNotYourWindows() {
        let lines = [agent(0, 30), you(0, 3)].compactMap(TimelineItem.init)
        #expect(lines.count == 1)
        let text = Timeline.condense(lines, zone: TimeZone(identifier: "UTC")!)
        #expect(text == "13:05–13:35 Claude Code agent working: x")
    }
}

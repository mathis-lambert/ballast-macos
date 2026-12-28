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
        let mine: Set = [grown.id, absorbed.id, held.id, unseen.id]
        let piece = AgentTime.Piece(projectId: project, interval: span(0, 70), agents: ["Claude Code"])
        let plan = AgentTime.reconcile(
            [piece], existing: [grown, absorbed, held, unseen], recordedHere: mine, yours: [], window: day)
        #expect(plan.delete.map(\.id) == [absorbed.id])
        // The held 50–60 stays as it is: the rest of the piece is 0–50 (the grown session) and 60–70 (new).
        #expect(plan.save.count == 2)
        #expect(plan.save[0].id == grown.id && plan.save[0].interval == span(0, 50))
        #expect(plan.save[1].kind == .agent && plan.save[1].version == 0 && plan.save[1].interval == span(60, 70))
        // Nothing changed: nothing to write.
        let settled = AgentTime.reconcile(
            [AgentTime.Piece(projectId: project, interval: span(0, 20), agents: ["Claude Code"])], existing: [grown],
            recordedHere: mine, yours: [], window: day)
        #expect(settled.save.isEmpty && settled.delete.isEmpty)
    }

    /// Finding 1: sessions an agent logged itself (MCP) or another Mac recorded are never moved, retitled or
    /// deleted, and the time they cover is not recorded again.
    @Test func reconcileOnlyChangesTheSessionsThisMacRecorded() {
        let project = UUID()
        let elsewhere = UUID()
        let logged = TimeEntry(
            projectId: project, kind: .agent, title: "Fixed the webhook retries", startedAt: at(0), endedAt: at(30),
            version: 2)
        let otherMac = TimeEntry(
            projectId: elsewhere, kind: .agent, title: "Codex", startedAt: at(40), endedAt: at(50), version: 1)
        let piece = AgentTime.Piece(projectId: project, interval: span(0, 60), agents: ["Claude Code"])
        let plan = AgentTime.reconcile(
            [piece], existing: [logged, otherMac], recordedHere: [], yours: [], window: day)
        #expect(plan.delete.isEmpty)
        #expect(!plan.save.contains { $0.id == logged.id || $0.id == otherMac.id })
        // Only what neither covers is recorded: 30–40 and 50–60, on new sessions.
        #expect(plan.save.compactMap(\.interval) == [span(30, 40), span(50, 60)])
        #expect(plan.save.allSatisfy { $0.version == 0 && $0.projectId == project })
        // A piece no recorded session overlaps never deletes theirs either.
        let none = AgentTime.reconcile([], existing: [logged, otherMac], recordedHere: [], yours: [], window: day)
        #expect(none.save.isEmpty && none.delete.isEmpty)
    }

    /// Finding 2: a run across the window's start, recorded when the window still held its start, is not
    /// recorded a second time for the part inside the window.
    @Test func aRunAcrossTheWindowStartIsNotRecordedTwice() {
        let project = UUID()
        let window = span(0, 24 * 60)
        let overnight = TimeEntry(
            projectId: project, kind: .agent, title: "Claude Code", startedAt: at(-120), endedAt: at(45), version: 1)
        // The events inside the window give the clipped stretch 0–45.
        let piece = AgentTime.Piece(projectId: project, interval: span(0, 45), agents: ["Claude Code"])
        let plan = AgentTime.reconcile(
            [piece], existing: [overnight], recordedHere: [overnight.id], yours: [], window: window)
        #expect(plan.save.isEmpty && plan.delete.isEmpty)
    }

    /// Finding 3: a stretch keeps the project it was recorded on when the client's usual project changes.
    @Test func aRecordedStretchKeepsItsProject() {
        let first = UUID()
        let usualNow = UUID()
        let recorded = TimeEntry(
            projectId: first, kind: .agent, title: "Claude Code", startedAt: at(0), endedAt: at(30), version: 1)
        // The same stretch, grown, now attributed to the client's new usual project.
        let piece = AgentTime.Piece(projectId: usualNow, interval: span(0, 40), agents: ["Claude Code"])
        let plan = AgentTime.reconcile(
            [piece], existing: [recorded], recordedHere: [recorded.id], yours: [], window: day)
        #expect(plan.delete.isEmpty)
        #expect(plan.save.count == 1)
        #expect(plan.save[0].id == recorded.id && plan.save[0].projectId == first)
        #expect(plan.save[0].interval == span(0, 40))
        // Two projects worked side by side keep a session each.
        let other = TimeEntry(
            projectId: usualNow, kind: .agent, title: "Codex", startedAt: at(0), endedAt: at(30), version: 1)
        let side = AgentTime.reconcile(
            [
                AgentTime.Piece(projectId: first, interval: span(0, 30), agents: ["Claude Code"]),
                AgentTime.Piece(projectId: usualNow, interval: span(0, 30), agents: ["Codex"]),
            ], existing: [recorded, other], recordedHere: [recorded.id, other.id], yours: [], window: day)
        #expect(side.save.isEmpty && side.delete.isEmpty)
    }

    /// Finding 4: when your own session now covers agent time this Mac recorded, the agent session shrinks,
    /// splits or goes; one a statement holds stays as it is.
    @Test func yourWorkTakesBackAgentTimeRecordedHere() {
        let project = UUID()
        func entry(_ from: Double, _ to: Double, held: Bool = false) -> TimeEntry {
            TimeEntry(
                projectId: project, kind: .agent, title: "Claude Code", startedAt: at(from), endedAt: at(to),
                statementId: held ? UUID() : nil, version: 1)
        }
        let split = entry(0, 60)
        let gone = entry(100, 110)
        let shrunk = entry(200, 240)
        let held = entry(300, 330, held: true)
        let yours = [span(20, 30), span(95, 115), span(230, 260), span(300, 330)]
        // No piece: the activity behind them was cleared, or it is older than the events kept.
        let plan = AgentTime.reconcile(
            [], existing: [split, gone, shrunk, held], recordedHere: [split.id, gone.id, shrunk.id, held.id],
            yours: yours, window: day)
        #expect(plan.delete.map(\.id) == [gone.id])
        #expect(plan.save.count == 3)
        #expect(plan.save[0].id == split.id && plan.save[0].interval == span(0, 20))
        #expect(plan.save[1].version == 0 && plan.save[1].projectId == project && plan.save[1].interval == span(30, 60))
        #expect(plan.save[2].id == shrunk.id && plan.save[2].interval == span(200, 230))
        #expect(!plan.save.contains { $0.id == held.id })
        // With the pieces as they are now (your time taken out), the same answer.
        let pieces = [
            AgentTime.Piece(projectId: project, interval: span(0, 20), agents: ["Claude Code"]),
            AgentTime.Piece(projectId: project, interval: span(30, 60), agents: ["Claude Code"]),
        ]
        let withPieces = AgentTime.reconcile(
            pieces, existing: [split], recordedHere: [split.id], yours: yours, window: day)
        #expect(withPieces.delete.isEmpty)
        #expect(withPieces.save.compactMap(\.interval) == [span(0, 20), span(30, 60)])
        #expect(withPieces.save[0].id == split.id)
    }

    private let day = span(-24 * 60, 24 * 60)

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

    @Test func timeYouDeletedIsNotRecordedAgain() {
        let piece = AgentTime.Piece(
            projectId: ellie, interval: DateInterval(start: at(0), end: at(60)), agents: ["Claude Code"])
        let window = DateInterval(start: at(-60), end: at(120))
        let plan = AgentTime.reconcile(
            [piece], existing: [], recordedHere: [], settled: [DateInterval(start: at(0), end: at(40))], yours: [],
            window: window)
        // Only what the agent did since is new.
        #expect(plan.save.map(\.startedAt) == [at(40)] && plan.delete.isEmpty)
    }

    @Test func anEmptyCutSplitsNothing() {
        let hour = DateInterval(start: at(0), end: at(60))
        #expect(AgentTime.subtracting([DateInterval(start: at(20), duration: 0)], from: [hour]) == [hour])
    }
}

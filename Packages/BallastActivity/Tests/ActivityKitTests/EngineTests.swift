import BallastCore
import Foundation
import Testing

@testable import ActivityKit

let paris = WorkingDay(timeZone: TimeZone(identifier: "Europe/Paris")!)
let ellie = UUID()
let hybird = WorkFolder(path: "/Users/me/Code/hybird", projectId: ellie)
let t0 = ISO8601.parse("2026-12-14T13:05:00Z")!

func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

func edit(_ minutes: Double, in folder: WorkFolder = hybird) -> ActivityEvent {
    ActivityEvent(source: SourceID("workFolder"), kind: .edit, start: at(minutes), path: folder.path + "/src/app.ts")
}

func focus(_ from: Double, _ to: Double, app: String = "com.apple.dt.Xcode", title: String? = nil) -> ActivityEvent {
    ActivityEvent(source: SourceID("appFocus"), kind: .focus, start: at(from), end: at(to), app: app, title: title)
}

func away(_ from: Double, _ to: Double, _ reason: AwayReason = .noInput) -> ActivityEvent {
    ActivityEvent(source: SourceID("idle"), kind: .away, start: at(from), end: at(to), hints: Hints(away: reason))
}

struct Harness {
    var engine = ActivityEngine()
    var running: TimeEntry?
    var history: [TimeEntry] = []

    var context: ActivityEngine.Context {
        .init(running: running, attribution: Attribution(folders: [hybird]), history: history, day: paris)
    }

    mutating func feed(_ event: ActivityEvent) -> [Proposal] { engine.ingest(event, context: context, now: event.end) }
    mutating func tick(_ minutes: Double) -> [Proposal] { engine.tick(context: context, now: at(minutes)) }
}

@Suite struct EngineTests {
    @Test func activityInALinkedFolderProposesAStartOncePerSpan() {
        var harness = Harness()
        #expect(harness.feed(focus(0, 3)).isEmpty)
        #expect(
            harness.feed(edit(4)) == [.start(StartProposal(projectId: ellie, since: at(4), folder: "hybird"))])
        #expect(harness.feed(edit(6)).isEmpty)
        // Back after lunch: a new span, a new proposal.
        #expect(harness.feed(edit(80)).count == 1)
    }

    @Test func aWindowTitleNeedsMinutesOfEvidenceBeforeProposing() {
        var harness = Harness()
        #expect(harness.feed(focus(0, 1, title: "app.ts — hybird")).isEmpty)
        let proposals = harness.feed(focus(1, 2.5, title: "routes.ts — hybird"))
        #expect(proposals == [.start(StartProposal(projectId: ellie, since: at(0), folder: nil))])
    }

    @Test func notNowHoldsTheProjectBackAcrossSpans() {
        var harness = Harness()
        guard case .start(let proposal) = harness.feed(edit(0)).first else {
            Issue.record("no proposal")
            return
        }
        harness.engine.holdBack(proposal, untracked: false, now: at(1))
        #expect(harness.feed(edit(30)).isEmpty)  // a new span, still held back
        #expect(harness.feed(edit(200)).count == 1)  // two hours later
    }

    @Test func workWithoutATimerIsRemindedOnceWithItsStart() {
        var harness = Harness()
        var reminders: [StartProposal] = []
        for minute in stride(from: 0.0, through: 60, by: 5) {
            for case .untracked(let proposal) in harness.feed(focus(minute, minute + 5, app: "com.figma.Desktop")) {
                reminders.append(proposal)
            }
        }
        #expect(reminders == [StartProposal(projectId: nil, since: at(0), folder: nil)])
    }

    @Test func aRunningTimerProposesNothingAndAStopHoldsItsProjectBack() {
        var harness = Harness()
        harness.running = TimeEntry(projectId: ellie, startedAt: at(-30))
        #expect(harness.feed(edit(0)).isEmpty)
        harness.running = nil
        harness.engine.timerStopped(projectId: ellie, at: at(1))
        #expect(harness.feed(edit(2)).isEmpty)
        #expect(harness.feed(edit(40)).count == 1)
    }

    @Test func timeAwayWhileTheTimerRunsIsAskedAboutPastTheThreshold() {
        var harness = Harness()
        let running = TimeEntry(projectId: ellie, startedAt: at(0))
        harness.running = running
        #expect(harness.feed(away(10, 15)).isEmpty)
        let asked = harness.feed(away(20, 45, .screenLocked))
        guard case .idle(let suggestion, let reason)? = asked.first, asked.count == 1 else {
            Issue.record("expected one idle proposal, got \(asked)")
            return
        }
        // Ready to store: its key dedupes it; the app only words it.
        #expect(reason == .screenLocked && suggestion.kind == .idle && suggestion.projectId == ellie)
        #expect(suggestion.interval == DateInterval(start: at(20), end: at(45)))
        #expect(suggestion.key == "idle:\(running.id):\(Int(at(20).timeIntervalSince1970))")
        // Away before the timer started is none of its business.
        #expect(harness.feed(away(-20, 30)).isEmpty)
    }

    @Test func timeAwayEndsTheSpan() {
        var harness = Harness()
        _ = harness.feed(focus(0, 20, app: "com.figma.Desktop"))
        _ = harness.feed(away(20, 35))
        #expect(harness.engine.span == nil)
        _ = harness.feed(focus(35, 40, app: "com.figma.Desktop"))
        #expect(harness.engine.span?.start == at(35))
    }

    @Test func aLongTimerIsAskedAboutOncePerDayByItsKey() {
        var harness = Harness()
        harness.running = TimeEntry(projectId: ellie, startedAt: at(0))
        #expect(harness.tick(60).isEmpty)
        // The store keeps one suggestion per key: the same working day gives the same key.
        let keys = [5 * 60.0, 6 * 60].map { minutes -> String? in
            guard case .longTimer(let suggestion)? = harness.tick(minutes).first else { return nil }
            return suggestion.key
        }
        #expect(keys[0] != nil && keys[0] == keys[1])
        #expect(keys[0]?.hasPrefix("long:\(harness.running!.id):") == true)
    }
}

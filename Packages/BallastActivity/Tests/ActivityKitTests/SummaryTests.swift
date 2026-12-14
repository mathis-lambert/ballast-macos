import BallastCore
import Foundation
import Testing

@testable import ActivityKit

private let utc = TimeZone(identifier: "UTC")!

private func item(_ from: Double, _ to: Double, _ app: String, _ title: String) -> TimelineItem {
    TimelineItem(start: at(from), end: at(to), kind: .focus, subject: app, detail: title)
}

@Suite struct TimelineTests {
    @Test func glancesAreDroppedAndTheSameAppIsOneStretch() {
        let text = Timeline.condense(
            [
                item(0, 10, "Xcode", "Engine.swift"),
                item(10, 10.2, "Slack", "general"),
                item(10.2, 30, "Xcode", "Timeline.swift"),
                item(30.5, 32, "Xcode", "Engine.swift"),
                TimelineItem(start: at(31), kind: .commit, subject: "ballast", detail: "Condense the timeline"),
                TimelineItem(start: at(31), kind: .commit, subject: "ballast", detail: "Condense the timeline"),
            ], zone: utc)
        #expect(
            text == """
                13:05–13:37 Xcode: Timeline.swift · Engine.swift
                13:36 commit in ballast: Condense the timeline
                """)
    }

    @Test func aLongDayStaysWithinTheLimitAndKeepsCommitsAndServices() {
        var items: [TimelineItem] = []
        for index in 0..<400 {
            let start = Double(index) * 2
            items.append(item(start, start + 1, index.isMultiple(of: 2) ? "Safari" : "Notes", "Page \(index)"))
        }
        items.append(TimelineItem(start: at(500), kind: .commit, subject: "ballast", detail: "Ship the engine"))
        items.append(
            TimelineItem(start: at(600), kind: .connector("linear"), subject: "linear", detail: "ENG-142 Onboarding"))
        let text = Timeline.condense(items, limit: 1500, zone: utc)
        #expect(text.count <= 1500)
        #expect(text.contains("Ship the engine") && text.contains("ENG-142 Onboarding"))
    }
}

@Suite struct WorkThreadTests {
    let earlier = [
        EarlierSession(
            entryId: UUID(), title: "Started the onboarding flow", projectId: ellie, end: at(-300),
            hints: ThreadHints(branches: ["ellie@feat/onboarding"], repositories: ["ellie"])),
        EarlierSession(
            entryId: UUID(), title: "Fixed the export", projectId: ellie, end: at(-60),
            hints: ThreadHints(repositories: ["ellie"])),
        EarlierSession(
            entryId: UUID(), title: "Reviewed ENG-142", projectId: UUID(), end: at(-1000),
            hints: ThreadHints(issues: ["ENG-142"])),
    ]

    @Test func theSameBranchContinuesTheMorningsSession() {
        let commits = [
            ActivityEvent(
                source: SourceID("git"), kind: .commit, start: at(0), title: "Finish onboarding",
                hints: Hints(repository: "Ellie", branch: "feat/onboarding"))
        ]
        #expect(WorkThread.continued(by: ThreadHints(commits), projectId: ellie, among: earlier) == earlier[0])
    }

    @Test func anIssueInATitleTiesSessionsAcrossProjects() {
        let page = ActivityEvent(
            source: SourceID("browser"), kind: .focus, start: at(0), end: at(5), title: "eng-142 is not an issue",
            url: "https://linear.app/team/issue/ENG-142/onboarding")
        #expect(WorkThread.continued(by: ThreadHints([page]), projectId: ellie, among: earlier) == earlier[2])
    }

    /// A connected service's events, as the server sends them.
    private func remote(_ hints: String) throws -> [ConnectorEvent] {
        let json =
            #"[{ "id": "e", "provider": "github", "at": "2026-12-14T10:00:00Z", "title": "PR", "hints": "#
            + hints + "}]"
        return try JSONDecoder.ballast.decode([ConnectorEvent].self, from: Data(json.utf8))
    }

    @Test func remoteHintsAreReadLikeLocalOnesAndTheTrunkTiesNothing() throws {
        let local = ThreadHints([
            ActivityEvent(
                source: SourceID("git"), kind: .commit, start: at(0), hints: Hints(repository: "Ellie", branch: "main"))
        ])
        let server = ThreadHints(try remote(#"{ "repository": "mathis/ellie", "branch": "main", "issue": "eng-7" }"#))
        #expect(local.branches.isEmpty && server.branches.isEmpty)
        #expect(local.repositories == ["ellie"] && server.repositories == ["ellie"])
        #expect(server.issues == ["ENG-7"])
        let branch = ThreadHints(try remote(#"{ "repository": "mathis/ellie", "branch": "feat/onboarding" }"#))
        #expect(branch.branches == ["ellie@feat/onboarding"])
    }

    @Test func earlierSessionsTakeTheEventsDuringThem() {
        let morning = TimeEntry(
            projectId: ellie, title: "Started the onboarding flow", startedAt: at(-300), endedAt: at(-200))
        let untitled = TimeEntry(projectId: ellie, startedAt: at(-150), endedAt: at(-100))
        let events = [
            ActivityEvent(
                source: SourceID("git"), kind: .commit, start: at(-250),
                hints: Hints(repository: "ellie", branch: "feat/onboarding")),
            ActivityEvent(
                source: SourceID("git"), kind: .commit, start: at(-120),
                hints: Hints(repository: "ellie", branch: "fix/x")),
        ]
        let sessions = EarlierSession.sessions([morning, untitled], events: events)
        #expect(sessions.map(\.entryId) == [morning.id])
        #expect(sessions.first?.hints.branches == ["ellie@feat/onboarding"])
    }

    @Test func aSessionTakesItsProjectsServiceEventsElseTheUnattributedOnes() throws {
        let other = UUID()
        let json = #"""
            [{ "id": "a", "provider": "github", "at": "2026-12-14T10:00:00Z", "title": "Ellie PR",
               "projectId": "\#(ellie.uuidString)" },
             { "id": "b", "provider": "linear", "at": "2026-12-14T10:05:00Z", "title": "Loose issue" },
             { "id": "c", "provider": "slack", "at": "2026-12-14T10:10:00Z", "title": "Other",
               "projectId": "\#(other.uuidString)" }]
            """#
        let events = try JSONDecoder.ballast.decode([ConnectorEvent].self, from: Data(json.utf8))
        #expect(SummaryRequest.events(events, for: ellie, client: nil).map(\.id) == ["a"])
        // No rule placed anything on this project: the unattributed events stand in, never another project's.
        #expect(SummaryRequest.events(events, for: UUID(), client: nil).map(\.id) == ["b"])
        let entry = TimeEntry(projectId: other, startedAt: at(0), endedAt: at(60))
        let request = SummaryRequest(
            session: entry, clientId: nil, end: at(60), project: "Other", language: "en", local: [], remote: events,
            earlier: [],
            zone: utc)
        #expect(request.remote.map(\.detail) == ["Other"])
    }

    @Test func withoutProjectEventsTheClientsComeBeforeTheUnattributedOnes() throws {
        let hybird = UUID()
        let other = UUID()
        let json = #"""
            [{ "id": "client", "provider": "linear", "at": "2026-12-14T10:00:00Z", "title": "Hybird triage",
               "projectId": null, "clientId": "\#(hybird.uuidString)" },
             { "id": "loose", "provider": "linear", "at": "2026-12-14T10:05:00Z", "title": "Loose issue" },
             { "id": "otherClient", "provider": "slack", "at": "2026-12-14T10:10:00Z", "title": "Other client",
               "clientId": "\#(other.uuidString)" },
             { "id": "project", "provider": "github", "at": "2026-12-14T10:15:00Z", "title": "Ellie PR",
               "projectId": "\#(ellie.uuidString)", "clientId": "\#(hybird.uuidString)" }]
            """#
        let events = try JSONDecoder.ballast.decode([ConnectorEvent].self, from: Data(json.utf8))
        #expect(SummaryRequest.events(events, for: ellie, client: hybird).map(\.id) == ["project"])
        #expect(SummaryRequest.events(events, for: UUID(), client: hybird).map(\.id) == ["client"])
        // Another client's project: never Hybird's events, nor the other client's whole-client ones by mistake.
        #expect(SummaryRequest.events(events, for: UUID(), client: UUID()).map(\.id) == ["loose"])
        #expect(SummaryRequest.events(events, for: UUID(), client: nil).map(\.id) == ["loose"])
    }

    @Test func aStoppedSessionsRequestFindsTheSessionItContinues() throws {
        let entry = TimeEntry(projectId: ellie, startedAt: at(0), endedAt: at(60))
        let request = SummaryRequest(
            session: entry, clientId: nil, end: at(60), project: "Hybird · Ellie", language: "fr", local: [],
            remote: try remote(#"{ "repository": "mathis/ellie", "branch": "feat/onboarding" }"#), earlier: earlier,
            zone: utc)
        #expect(request.earlier == earlier[0])
        #expect(request.remote.map(\.subject) == ["github"] && request.entryId == entry.id)
    }

    @Test func theSameRepositoryAloneIsNotAThread() {
        let hints = ThreadHints(repositories: ["ellie"])
        #expect(WorkThread.continued(by: hints, projectId: nil, among: earlier) == nil)
    }
}

/// A summarizer that answers what it is told and remembers what it was asked.
private final class Fake: SessionSummarizer, @unchecked Sendable {
    let kind: SummarizerKind
    var unavailable: SummarizerUnavailability?
    var fails = false
    var asked: [SummaryRequest] = []

    init(_ kind: SummarizerKind, unavailable: SummarizerUnavailability? = nil, fails: Bool = false) {
        self.kind = kind
        self.unavailable = unavailable
        self.fails = fails
    }

    func unavailability() async -> SummarizerUnavailability? { unavailable }

    func summarize(_ request: SummaryRequest) async throws -> SessionSummary {
        asked.append(request)
        if fails { throw CancellationError() }
        return SessionSummary(title: "by \(kind.rawValue)")
    }
}

@Suite struct SummarizerTests {
    let request = SummaryRequest(
        interval: DateInterval(start: at(0), end: at(60)), projectId: ellie, entryId: nil, project: "Hybird · Ellie",
        language: "fr", local: [item(0, 60, "Xcode", "Onboarding.swift")])

    @Test func byDefaultTheMacWritesWhenItCanElseTheServerWithTheTimeline() async {
        let onDevice = Fake(.onDevice)
        let server = Fake(.server)
        let summary = await Summarizers(onDevice: onDevice, server: server).summarize(request, preference: nil)
        #expect(summary?.1 == .onDevice && server.asked.isEmpty)

        onDevice.unavailable = .deviceNotEligible
        let fallback = await Summarizers(onDevice: onDevice, server: server).summarize(request, preference: nil)
        #expect(fallback?.1 == .server)
        #expect(server.asked.last?.local.isEmpty == false)
    }

    @Test func whenTheMacFailsTheServerWritesWithoutThisMacsTimeline() async {
        let server = Fake(.server)
        let summary = await Summarizers(onDevice: Fake(.onDevice, fails: true), server: server)
            .summarize(request, preference: .onDevice)
        #expect(summary?.1 == .server)
        #expect(server.asked.first?.local.isEmpty == true)
    }

    @Test(arguments: [SummarizerUnavailability.signedOut, .serverNotConfigured])
    func whenTheServerIsChosenButCantWriteTheMacWrites(_ reason: SummarizerUnavailability) async {
        let summary = await Summarizers(onDevice: Fake(.onDevice), server: Fake(.server, unavailable: reason))
            .summarize(request, preference: .server)
        #expect(summary?.1 == .onDevice)
    }

    @Test func nobodyAvailableMeansNoProposal() async {
        let summary = await Summarizers(
            onDevice: Fake(.onDevice, unavailable: .appleIntelligenceOff), server: Fake(.server, fails: true)
        ).summarize(request, preference: nil)
        #expect(summary == nil)
    }

    @Test func thePromptNamesTheEarlierSessionAndTheLanguage() {
        var request = request
        request.earlier = EarlierSession(
            entryId: UUID(), title: "Commencé l’onboarding", projectId: ellie, end: at(-60), hints: ThreadHints())
        #expect(SummaryPrompt.prompt(request).contains("\"Commencé l’onboarding\""))
        #expect(SummaryPrompt.instructions(language: "fr").contains("in French"))
    }
}

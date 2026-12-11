import Foundation
import Testing

@testable import BallastCore

private let paris = WorkingDay(timeZone: TimeZone(identifier: "Europe/Paris")!)

private func at(_ string: String) -> Date { ISO8601.parse(string)! }

@Suite struct WorkingDayTests {
    @Test func aSessionAfterMidnightBelongsToTheEveningBefore() {
        #expect(paris.day(of: at("2026-12-11T03:30:00Z")) == "2026-12-10")  // 04:30 in Paris
        #expect(paris.day(of: at("2026-12-11T04:30:00Z")) == "2026-12-11")  // 05:30 in Paris
        #expect(paris.start(of: "2026-12-11") == at("2026-12-11T04:00:00Z"))
    }

    @Test func weeksStartOnMonday() {
        let week = paris.week(containing: at("2026-12-11T10:00:00Z"))  // a Friday
        #expect(week.start == at("2026-12-07T04:00:00Z"))
        #expect(paris.days(ofWeekContaining: at("2026-12-11T10:00:00Z")).count == 7)
        #expect(paris.daysLeft(until: "2026-12-31", from: at("2026-12-11T10:00:00Z")) == 21)
    }
}

@Suite struct QuickEntryTests {
    let client = Client(id: UUID(), legalName: "Hybird Energy SAS", displayName: "Hybird")
    var projects: [Project] {
        [
            Project(id: UUID(), clientId: client.id, name: "Data pipeline"),
            Project(id: UUID(), clientId: client.id, name: "Ellie"),
        ]
    }

    @Test func readsADurationAProjectAndATitle() {
        let projects = projects
        let now = at("2026-12-11T15:00:00Z")
        let entry = QuickEntry.parse("1h30 review Ellie", projects: projects, clients: [client], now: now, day: paris)
        #expect(entry.projectId == projects[1].id)
        #expect(entry.title == "review")
        #expect(entry.interval == DateInterval(start: now.addingTimeInterval(-5400), end: now))
    }

    @Test func readsATimeRangeAndAClient() {
        let projects = projects
        let entry = QuickEntry.parse(
            "9-10h30 standup hybird", projects: projects, clients: [client], now: at("2026-12-11T15:00:00Z"), day: paris
        )
        #expect(entry.projectId == projects[0].id)
        #expect(entry.title == "standup")
        #expect(entry.interval == DateInterval(start: at("2026-12-11T08:00:00Z"), end: at("2026-12-11T09:30:00Z")))
    }

    @Test func withoutATimeItStartsATimer() {
        let projects = projects
        let entry = QuickEntry.parse("pipe backfill", projects: projects, clients: [client], day: paris)
        #expect(entry.startsTimer)
        #expect(entry.projectId == projects[0].id)
        #expect(entry.title == "backfill")
    }

    @Test func durations() {
        #expect(QuickEntry.parseDuration("45min") == 2700)
        #expect(QuickEntry.parseDuration("1,5h") == 5400)
        #expect(QuickEntry.parseDuration("2h") == 7200)
        #expect(QuickEntry.parseDuration("1:15") == 4500)
        #expect(QuickEntry.parseDuration("review") == nil)
    }
}

@Suite struct OAuthTests {
    @Test func pkceIsTheURLSafeSHA256OfTheVerifier() {
        #expect(
            OAuth.challenge(for: "dBjftJeZ4CVP-mJ0NcjEHtWqgiEqpKDR9GT0yP5KwYM")
                == "T_X39L0coav3fDrGIh8ONHyYHEevsW6z79feUMxbWa4")
    }

    @Test func serverURLs() {
        #expect(OAuth.serverURL(from: "ballast.example.com")?.absoluteString == "https://ballast.example.com")
        #expect(OAuth.serverURL(from: "localhost:3101")?.absoluteString == "http://localhost:3101")
        #expect(OAuth.serverURL(from: "http://ballast.example.com") == nil)
        #expect(
            OAuth.serverURL(from: "ballast://connect?server=https%3A%2F%2Fballast.example.com%2Fsettings")?
                .absoluteString
                == "https://ballast.example.com")
    }

    @Test func theAuthorizationRequestAsksForTheRESTAPI() throws {
        let metadata = OAuth.Metadata(
            issuer: "https://b.example", authorizationEndpoint: "https://b.example/oauth/authorize",
            tokenEndpoint: "https://b.example/oauth/token", registrationEndpoint: "https://b.example/oauth/register",
            revocationEndpoint: nil)
        let pending = OAuth.begin(.init(issuer: URL(string: "https://b.example")!, clientId: "c", metadata: metadata))
        let items = URLComponents(url: pending.url, resolvingAgainstBaseURL: false)!.queryItems!
        #expect(items.first { $0.name == "resource" }?.value == "https://b.example/api/v1")
        #expect(items.first { $0.name == "code_challenge" }?.value == OAuth.challenge(for: pending.verifier))
        #expect(items.first { $0.name == "redirect_uri" }?.value == "ballast://oauth/callback")
    }
}

@Suite struct DetectTests {
    @Test func uncoveredTimeLeavesOutSessions() {
        let start = at("2026-12-11T09:00:00Z")
        let entry = TimeEntry(
            projectId: UUID(), startedAt: start.addingTimeInterval(1800), endedAt: start.addingTimeInterval(3600))
        let gaps = Detect.uncovered(DateInterval(start: start, duration: 7200), by: [entry])
        #expect(
            gaps == [
                DateInterval(start: start, duration: 1800),
                DateInterval(start: start.addingTimeInterval(3600), duration: 3600),
            ])
    }

    @Test func commitsCloseTogetherAreOneSession() {
        let t = at("2026-12-11T09:00:00Z")
        let commits = [0, 40, 70, 300].map {
            Detect.Commit(hash: "\($0)", date: t.addingTimeInterval(Double($0) * 60), subject: "c")
        }
        let sessions = Detect.sessions(from: commits)
        #expect(sessions.count == 2)
        #expect(
            sessions[0].interval == DateInterval(start: t.addingTimeInterval(-1800), end: t.addingTimeInterval(4200)))
    }

    @Test func aTimerAcrossTheNightIsUnusual() {
        let running = TimeEntry(projectId: UUID(), startedAt: at("2026-12-10T17:00:00Z"))
        #expect(Detect.isUnusuallyLong(running, history: [], day: paris, now: at("2026-12-11T08:00:00Z")))
        #expect(!Detect.isUnusuallyLong(running, history: [], day: paris, now: at("2026-12-10T18:00:00Z")))
    }
}

@Suite struct TotalsTests {
    @Test func unbilledCountsFinishedBillableSessionsPerClient() {
        let client = UUID()
        let project = Project(id: UUID(), clientId: client, name: "P")
        let start = Date.now.addingTimeInterval(-10_000)
        let entries = [
            TimeEntry(
                projectId: project.id, startedAt: start, endedAt: start.addingTimeInterval(5400), hourlyRate: "80",
                currency: "EUR"),
            TimeEntry(
                projectId: project.id, startedAt: start, endedAt: start.addingTimeInterval(1800), billable: false,
                hourlyRate: "80", currency: "EUR"),
            TimeEntry(projectId: project.id, startedAt: start, hourlyRate: "80", currency: "EUR"),
        ]
        let rows = Totals.unbilled(entries: entries, projects: [project])
        #expect(rows.count == 1)
        #expect(rows[0].hours == Decimal(string: "1.5"))
        #expect(rows[0].value["EUR"] == 120)
        #expect(rows[0].complete)
    }
}

@Suite struct BudgetTests {
    @Test func aContractCountsBillableTimeOfItsPeriodIncludingTheRunningTimer() throws {
        let client = UUID()
        let mine = Project(id: UUID(), clientId: client, name: "Agent platform")
        let other = Project(id: UUID(), clientId: UUID(), name: "Elsewhere")
        let budget = try JSONDecoder.ballast.decode(
            BudgetUsage.self,
            from: Data(
                """
                {"contractId":"\(UUID())","clientId":"\(client)","projectId":null,"from":"2026-12-01","to":"2026-12-31",
                 "volumeHours":"40.00","usedHours":"0","remainingHours":"40","percent":"0","state":"ok"}
                """.utf8))
        let now = at("2026-12-11T15:00:00Z")
        let entries = [
            TimeEntry(projectId: mine.id, startedAt: at("2026-12-10T08:00:00Z"), endedAt: at("2026-12-10T10:00:00Z")),
            TimeEntry(projectId: mine.id, startedAt: at("2026-12-11T14:00:00Z")),  // running: 1 h so far
            TimeEntry(projectId: mine.id, startedAt: at("2026-11-30T08:00:00Z"), endedAt: at("2026-11-30T12:00:00Z")),
            TimeEntry(
                projectId: mine.id, startedAt: at("2026-12-09T08:00:00Z"), endedAt: at("2026-12-09T09:00:00Z"),
                billable: false),
            TimeEntry(projectId: other.id, startedAt: at("2026-12-09T08:00:00Z"), endedAt: at("2026-12-09T09:00:00Z")),
        ]
        #expect(
            Totals.budgetSeconds(budget, entries: entries, projects: [mine, other], day: paris, now: now) == 3 * 3600)
    }
}

@Suite struct CalendarTests {
    private func entry(_ start: String, hours: Double) -> TimeEntry {
        TimeEntry(projectId: UUID(), startedAt: at(start), endedAt: at(start).addingTimeInterval(hours * 3600))
    }

    @Test func overlappingSessionsShareTheirClusterWidth() {
        let first = entry("2026-12-07T08:00:00Z", hours: 2)
        let second = entry("2026-12-07T09:00:00Z", hours: 2)
        let third = entry("2026-12-07T11:00:00Z", hours: 1)
        let slots = CalendarLayout.slots(for: [third, first, second], now: .now)
        #expect(slots.map(\.columns) == [2, 2, 1])
        #expect(slots.map(\.column) == [0, 1, 0])
    }

    @Test func movesSnapToQuarterHoursAndKeepAMinimumLength() {
        let session = entry("2026-12-07T09:00:00Z", hours: 1)
        let move = CalendarMove(dx: 290, dy: 37, hourHeight: 60, dayWidth: 140, resizing: false)
        #expect(move == CalendarMove(minutes: 30, days: 2))
        let moved = move.applied(to: session, calendar: paris.calendar)
        #expect(moved.startedAt == at("2026-12-09T09:30:00Z"))
        #expect(moved.seconds() == 3600)
        let shrunk = CalendarMove(dx: 400, dy: -200, hourHeight: 60, dayWidth: 140, resizing: true)
        #expect(shrunk.days == 0)
        #expect(shrunk.applied(to: session, calendar: paris.calendar).seconds() == CalendarMove.minimumDuration)
    }

    @Test func aMoveAcrossDaylightSavingKeepsTheTimeOfDay() {
        // Saturday 28 March 2026, 10:00 in Paris (UTC+1), moved a day later lands at 10:00 UTC+2.
        let session = entry("2026-03-28T09:00:00Z", hours: 1)
        let moved = CalendarMove(minutes: 0, days: 1).applied(to: session, calendar: paris.calendar)
        #expect(moved.startedAt == at("2026-03-29T08:00:00Z"))
    }

    @Test func drawingSnapsToQuarterHoursInEitherDirection() {
        #expect(CalendarLayout.drawnRange(fromY: 545, toY: 638, hourHeight: 60) == 540...645)
        #expect(CalendarLayout.drawnRange(fromY: 638, toY: 545, hourHeight: 60) == 540...645)
        #expect(CalendarLayout.drawnRange(fromY: 600, toY: 603, hourHeight: 60) == 600...615)
        #expect(CalendarLayout.drawnRange(fromY: 1430, toY: 1500, hourHeight: 60) == 1425...1440)
    }
}

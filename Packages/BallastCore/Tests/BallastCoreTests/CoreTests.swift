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

    @Test func aClientGoesToItsLastTrackedActiveProjectElseItsFirstByName() {
        var projects = projects + [Project(id: UUID(), clientId: client.id, name: "archive")]
        let other = Project(id: UUID(), clientId: UUID(), name: "Elsewhere")
        #expect(QuickEntry.project(ofClient: client.id, projects: projects, recent: []) == projects[2].id)
        projects[2].archivedAt = .now
        #expect(QuickEntry.project(ofClient: client.id, projects: projects, recent: []) == projects[0].id)
        let recent = [
            TimeEntry(projectId: other.id, startedAt: at("2026-12-11T12:00:00Z")),
            TimeEntry(projectId: projects[1].id, startedAt: at("2026-12-11T09:00:00Z")),
            TimeEntry(projectId: projects[0].id, startedAt: at("2026-12-10T09:00:00Z")),
            TimeEntry(projectId: projects[2].id, startedAt: at("2026-12-11T11:00:00Z")),
        ]
        #expect(QuickEntry.project(ofClient: client.id, projects: projects + [other], recent: recent) == projects[1].id)
        // The typed client name follows the same rule.
        let entry = QuickEntry.parse("call hybird", projects: projects, clients: [client], recent: recent, day: paris)
        #expect(entry.projectId == projects[1].id)
    }

    @Test func withoutATimeItStartsATimer() {
        let projects = projects
        let entry = QuickEntry.parse("pipe backfill", projects: projects, clients: [client], day: paris)
        #expect(entry.interval == nil)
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

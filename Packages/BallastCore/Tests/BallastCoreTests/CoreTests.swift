import Foundation
import GRDB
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
    let client = Client(id: UUID(), name: "Hybird Energy")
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

    @Test func otherScriptsDigitsAreWords() {
        let entry = QuickEntry.parse(
            "３h review", projects: [], clients: [], recent: [], now: .now, day: WorkingDay(timeZone: .gmt))
        #expect(entry.interval == nil)
    }

    @Test func durations() {
        #expect(QuickEntry.parseDuration("45min") == 2700)
        #expect(QuickEntry.parseDuration("1,5h") == 5400)
        #expect(QuickEntry.parseDuration("2h") == 7200)
        #expect(QuickEntry.parseDuration("1:15") == 4500)
        #expect(QuickEntry.parseDuration("review") == nil)
    }
}

/// Gives every request the same answer, after `before`.
private struct Answers: Transport {
    let status: Int
    let body: String
    let before: @Sendable () -> Void
    init(_ status: Int, _ body: String, before: @escaping @Sendable () -> Void = {}) {
        self.status = status
        self.body = body
        self.before = before
    }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        before()
        return (
            Data(body.utf8),
            HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        )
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

    /// A hostile server that names the real sign-in page can't collect the code, nor the tokens.
    @Test func endpointsBelongToTheIssuer() {
        func metadata(token: String, issuer: String = "https://b.example") -> OAuth.Metadata {
            OAuth.Metadata(
                issuer: issuer, authorizationEndpoint: "\(issuer)/oauth/authorize", tokenEndpoint: token,
                registrationEndpoint: "\(issuer)/oauth/register")
        }
        #expect(OAuth.isTrustworthy(metadata(token: "https://b.example/oauth/token")))
        #expect(OAuth.isTrustworthy(metadata(token: "http://localhost:3101/t", issuer: "http://localhost:3101")))
        #expect(!OAuth.isTrustworthy(metadata(token: "https://evil.example/oauth/token")))
        #expect(!OAuth.isTrustworthy(metadata(token: "http://b.example/oauth/token")))
        #expect(!OAuth.isTrustworthy(metadata(token: "")))
        let issuer = URL(string: "https://b.example")!
        #expect(OAuth.apiServer(URL(string: "https://evil.example")!, issuer: issuer) == issuer)
        let local = URL(string: "http://localhost:3101")!
        #expect(OAuth.apiServer(local, issuer: issuer) == local)
    }

    @Test func onlyAnOAuthErrorSignsOut() async throws {
        let account = OAuth.Account(
            issuer: URL(string: "https://b.example")!, clientId: "c",
            metadata: OAuth.Metadata(
                issuer: "https://b.example", authorizationEndpoint: "https://b.example/a",
                tokenEndpoint: "https://b.example/t", registrationEndpoint: "https://b.example/r"))
        let expired = OAuth.Tokens(accessToken: "a", refreshToken: "r", expiresAt: .distantPast, scope: "read")
        let store = MemoryTokens()
        store.save(expired)
        let proxy = AuthSession(account: account, store: store, transport: Answers(404, "404 page not found"))
        await #expect(throws: APIError.unavailable(status: 404)) { try await proxy.accessToken() }
        #expect(store.load() == expired)
        let refusal = AuthSession(
            account: account, store: store, transport: Answers(400, #"{"error":"invalid_grant"}"#))
        await #expect(throws: APIError.signedOut) { try await refusal.accessToken() }
        #expect(store.load() == nil)
    }

    @Test func aRefreshThatEndsAfterASignOutKeepsNothing() async throws {
        let store = MemoryTokens()
        store.save(OAuth.Tokens(accessToken: "a", refreshToken: "r", expiresAt: .distantPast, scope: "read"))
        let account = OAuth.Account(
            issuer: URL(string: "https://b.example")!, clientId: "c",
            metadata: OAuth.Metadata(
                issuer: "https://b.example", authorizationEndpoint: "https://b.example/a",
                tokenEndpoint: "https://b.example/t", registrationEndpoint: "https://b.example/r"))
        let fresh = Answers(200, #"{"access_token":"b","refresh_token":"s","expires_in":60}"#) { store.save(nil) }
        let session = AuthSession(account: account, store: store, transport: fresh)
        await #expect(throws: CancellationError.self) { try await session.accessToken() }
        #expect(store.load() == nil)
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

@Suite struct MigrationTests {
    /// A mirror from before statements keeps its sessions and clients: invoices become statements, the display
    /// name becomes the name.
    /// Up to v4, which drops the prices Ballast no longer holds.
    @Test func v3KeepsWhatWasSynced() throws {
        let queue = try DatabaseQueue()
        try LocalStore.migrator.migrate(queue, upTo: "v2")
        let client = UUID()
        let entry = UUID()
        let invoice = UUID()
        try queue.write { db in
            try db.execute(
                sql:
                    "INSERT INTO client (id, legalName, displayName, currency) VALUES (?, 'Hybird Energy ApS', 'Hybird', 'DKK')",
                arguments: [client])
            try db.execute(
                sql: """
                    INSERT INTO entry (id, projectId, title, startedAt, endedAt, billable, hourlyRate, currency, invoiceId,
                    version, seq, updatedAt) VALUES (?, ?, 'Ellie', '2026-12-01 09:00:00.000', '2026-12-01 10:00:00.000', 1,
                    '600', 'DKK', ?, 1, 1, '2026-12-01 10:00:00.000')
                    """, arguments: [entry, UUID(), invoice])
        }
        try LocalStore.migrator.migrate(queue)
        try queue.read { db in
            #expect(try Client.fetchOne(db, key: client)?.name == "Hybird")
            let migrated = try TimeEntry.fetchOne(db, key: entry)
            #expect(migrated?.statementId == invoice)
            #expect(migrated?.kind == .work)
        }
    }
}

@Suite struct BillingTodoTests {
    let hybird = UUID()
    let acme = UUID()

    func unbilled(_ client: UUID, _ name: String, from: String, to: String = "2026-11-30") -> Unbilled {
        Unbilled(clientId: client, clientName: name, hours: "16.96", sessions: 15, from: from, to: to)
    }

    @Test func aFinishedMonthWithUnbilledTimeIsToPrepare() {
        let todo = BillingTodo.list(
            statements: [], unbilled: [unbilled(hybird, "Hybird", from: "2026-11-28")], today: "2026-12-02")
        #expect(todo == [.prepare(clientId: hybird, clientName: "Hybird", month: "2026-11", hours: "16.96")])
        // Time over several months, or running into this one: what is unbilled, without a month.
        #expect(
            BillingTodo.list(
                statements: [],
                unbilled: [
                    Unbilled(
                        clientId: hybird, clientName: "Hybird", hours: "40.00", sessions: 30, from: "2026-10-20",
                        to: "2026-12-10")
                ], today: "2026-12-15")
                == [.prepare(clientId: hybird, clientName: "Hybird", month: nil, hours: "40.00")])
        // This month's time waits for the month to end.
        #expect(
            BillingTodo.list(
                statements: [], unbilled: [unbilled(hybird, "Hybird", from: "2026-12-01", to: "2026-12-14")],
                today: "2026-12-15"
            )
            .isEmpty)
    }

    @Test func aDraftIsReviewedInsteadOfPreparedAgain() {
        let draft = Statement(
            id: UUID(), clientId: hybird, clientName: "Hybird", periodFrom: "2026-11-01", periodTo: "2026-11-30")
        let handedOff = Statement(
            id: UUID(), clientId: acme, clientName: "Acme", periodFrom: "2026-10-01", periodTo: "2026-10-31",
            state: .handedOff)
        let todo = BillingTodo.list(
            statements: [handedOff, draft],
            unbilled: [unbilled(hybird, "Hybird", from: "2026-11-03"), unbilled(acme, "Acme", from: "2026-11-10")],
            today: "2026-12-02")
        #expect(
            todo == [.review(draft), .prepare(clientId: acme, clientName: "Acme", month: "2026-11", hours: "16.96")])
    }
}

@Suite struct StoreTests {
    private let project = UUID()
    private let noon = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ minutes: Double) -> Date { noon.addingTimeInterval(minutes * 60) }

    @Test func anAgentsRunningSessionIsNotYourTimer() throws {
        let store = try LocalStore()
        let agent = TimeEntry(projectId: project, kind: .agent, title: "Claude Code", startedAt: at(0))
        try store.save(agent)
        #expect(try store.running() == nil)
        try store.start(projectId: project, title: "", at: at(10))
        try store.stop(at: at(20))
        #expect(try store.entry(agent.id)?.endedAt == nil)
    }

    @Test func startingStopsEveryRunningSession() throws {
        let store = try LocalStore()
        let two = [TimeEntry(projectId: project, startedAt: at(0)), TimeEntry(projectId: project, startedAt: at(5))]
        for entry in two { try store.save(entry) }
        try store.start(projectId: project, title: "", at: at(10))
        for entry in two { #expect(try store.entry(entry.id)?.endedAt == at(10)) }
    }

    @Test func aLongDescriptionIsCutWhereTheServerWouldRefuseIt() throws {
        let store = try LocalStore()
        let entry = try store.start(projectId: project, title: String(repeating: "👩‍💻", count: 200), at: at(0))
        #expect(entry.title.utf16.count == 300)
        #expect(try store.outbox().first?.payload?.title == entry.title)
    }

    @Test func takingAGapOutKeepsTheRestOfTheSession() throws {
        let store = try LocalStore()
        let gap = DateInterval(start: at(30), end: at(60))
        let entry = TimeEntry(
            projectId: project, title: "review", startedAt: at(0), endedAt: at(90), billable: false)
        try store.save(entry)
        // Another timer runs since: it isn't the one the gap belongs to.
        let other = try store.start(projectId: UUID(), title: "", at: at(100))
        try store.takeOut(gap, resume: true)
        #expect(try store.entry(entry.id)?.endedAt == at(30))
        #expect(try store.running()?.id == other.id)
        let rest = try #require(try store.recentEntries(limit: 5).first { $0.startedAt == at(60) })
        #expect(rest.endedAt == at(90) && rest.title == "review" && !rest.billable)
    }

    @Test func aStopWhenAwayLeavesNothingAfterTheGap() throws {
        let store = try LocalStore()
        let entry = try store.start(projectId: project, title: "", at: at(0))
        try store.takeOut(DateInterval(start: at(30), end: at(60)), resume: false)
        #expect(try store.running() == nil)
        #expect(try store.recentEntries(limit: 5).map(\.id) == [entry.id])
    }

    @Test func agentTimeYouDeleteOrChangeIsSettled() throws {
        let store = try LocalStore()
        let deleted = TimeEntry(projectId: project, kind: .agent, startedAt: at(0), endedAt: at(30))
        var changed = TimeEntry(projectId: project, kind: .agent, startedAt: at(60), endedAt: at(90))
        let untouched = TimeEntry(projectId: project, kind: .agent, startedAt: at(120), endedAt: at(150))
        try store.recordAgentTime(save: [deleted, changed, untouched], delete: [])
        try store.delete(deleted.id)
        changed.title = "Refactoring"
        try store.save(changed)
        #expect(try store.agentEntriesRecordedHere() == [untouched.id])
        #expect(
            try store.agentTimeSettled() == [
                DateInterval(start: at(0), end: at(30)), DateInterval(start: at(60), end: at(90)),
            ])
        // Its own upkeep isn't your decision.
        try store.recordAgentTime(save: [], delete: [untouched])
        #expect(try store.agentTimeSettled().count == 2)
    }
}

@Suite struct AnnouncedMonthsTests {
    private func todo(_ client: UUID, _ month: String?) -> BillingTodo {
        .prepare(clientId: client, clientName: "Acme", month: month, hours: "2.00")
    }

    @Test func aMonthIsAnnouncedOnce() {
        let todos = [todo(UUID(), "2026-11"), todo(UUID(), nil)]
        let first = BillingTodo.announcing(todos, announced: [], today: "2026-12-02")
        #expect(first.new == todos)
        let again = BillingTodo.announcing(todos, announced: first.announced, today: "2026-12-03")
        #expect(again.new.isEmpty && again.announced == first.announced)
        // Time over several months is said again the next month.
        #expect(BillingTodo.announcing(todos, announced: first.announced, today: "2027-01-04").new == [todos[1]])
    }

    @Test func monthsStillDueAreNeverForgotten() {
        let todos = (0..<60).map { _ in todo(UUID(), "2026-11") }
        let old = (0..<80).map { "old-\($0)" }
        let first = BillingTodo.announcing(todos, announced: old, today: "2026-12-02")
        #expect(first.new.count == 60 && first.announced.count == 110)
        #expect(first.announced.first == "old-30")
        #expect(BillingTodo.announcing(todos, announced: first.announced, today: "2026-12-02").new.isEmpty)
    }
}

import BallastCore
import Foundation
import Testing

@testable import ActivityKit

@Suite struct AttributionTests {
    let design = UUID()
    let api = UUID()

    var attribution: Attribution {
        Attribution(
            folders: [hybird, WorkFolder(path: "/Users/me/Code/hybird-api", target: .project(api))],
            rules: [
                AttributionRule(match: .app, pattern: "com.figma.Desktop", target: .project(design)),
                AttributionRule(match: .domain, pattern: "hybird.atlassian.net", target: .project(ellie)),
            ])
    }

    @Test func aFileBelongsToItsFolderNotToOneWithTheSamePrefix() {
        let file = ActivityEvent(
            source: SourceID("x"), kind: .edit, start: t0, path: "/Users/me/Code/hybird-api/src/main.ts")
        #expect(attribution.target(for: file) == .project(api))
    }

    @Test func repositoriesRulesAndTitlesAttributeInThatOrder() {
        var commit = ActivityEvent(source: SourceID("x"), kind: .commit, start: t0)
        commit.hints.repository = "mathis/hybird-api"
        #expect(attribution.target(for: commit) == .project(api))
        #expect(attribution.target(for: focus(0, 1, app: "com.figma.Desktop", title: "hybird")) == .project(design))
        var page = focus(0, 1, app: "com.apple.Safari")
        page.url = "https://hybird.atlassian.net/browse/ELL-3"
        #expect(attribution.target(for: page) == .project(ellie))
        #expect(attribution.target(for: focus(0, 1, title: "main.ts — hybird-api")) == .project(api))
        #expect(attribution.target(for: focus(0, 1, title: "hybirdish notes")) == nil)
    }

    struct Stored: Codable {
        @Lossy var folders: [WorkFolder]
        @Lossy var rules: [AttributionRule]
    }

    @Test func earlierPreferencesLinkingAProjectReadAsProjectTargets() throws {
        let old = #"""
            { "folders": [{ "path": "/Users/me/Code/hybird", "projectId": "\#(ellie.uuidString)" },
                          { "path": "/Users/me/Notes" }],
              "rules": [{ "id": "\#(UUID().uuidString)", "match": "domain", "pattern": "hybird.atlassian.net",
                          "projectId": "\#(design.uuidString)" }] }
            """#
        let stored = try JSONDecoder().decode(Stored.self, from: Data(old.utf8))
        #expect(stored.folders.map(\.target) == [.project(ellie), nil])
        #expect(stored.rules.map(\.target) == [.project(design)])
        // Saved again, a client target survives the round trip.
        var next = stored
        next.folders[1].target = .client(api)
        let again = try JSONDecoder().decode(Stored.self, from: JSONEncoder().encode(next))
        #expect(again.folders.map(\.target) == [.project(ellie), .client(api)] && again.rules == stored.rules)
    }

    @Test func whatIsSavedStillReadsInABuildThatKnowsOnlyProjects() throws {
        // The shape of the earlier build's folders and rules: a required project on a rule.
        struct EarlierFolder: Decodable {
            var path: String
            var projectId: UUID?
        }
        struct EarlierRule: Decodable {
            var id: UUID
            var pattern: String
            var projectId: UUID
        }
        let folders = [WorkFolder(path: "/a", target: .project(ellie)), WorkFolder(path: "/b", target: .client(api))]
        let earlier = try JSONDecoder().decode([EarlierFolder].self, from: JSONEncoder().encode(folders))
        #expect(earlier.map(\.projectId) == [ellie, nil])
        let rule = AttributionRule(match: .app, pattern: "com.figma.Desktop", target: .project(design))
        #expect(try JSONDecoder().decode(EarlierRule.self, from: JSONEncoder().encode(rule)).projectId == design)
    }

    @Test func aMalformedFolderOrRuleIsDroppedAloneAndAMissingListIsEmpty() throws {
        let json = #"""
            { "folders": [{ "path": "/a", "projectId": "not-a-uuid" }, { "path": "/b", "clientId": "\#(api.uuidString)" },
                          { "nopath": true }],
              "rules": [{ "id": "\#(UUID().uuidString)", "match": "domain", "pattern": "x.com" },
                        { "id": "\#(UUID().uuidString)", "match": "teleport", "pattern": "x", "projectId": "\#(ellie.uuidString)" },
                        { "id": "\#(UUID().uuidString)", "match": "app", "pattern": "y", "clientId": "\#(api.uuidString)" }] }
            """#
        let stored = try JSONDecoder().decode(Stored.self, from: Data(json.utf8))
        #expect(stored.folders.map(\.path) == ["/b"] && stored.folders.first?.target == .client(api))
        #expect(stored.rules.map(\.pattern) == ["y"] && stored.rules.first?.target == .client(api))
        #expect(try JSONDecoder().decode(Stored.self, from: Data("{}".utf8)).folders.isEmpty)
    }

    @Test func anUnlinkedFolderInsideALinkedOneTakesItsTarget() {
        let client = UUID()
        let attribution = Attribution(folders: [
            WorkFolder(path: "/Users/me/Code/hybird", target: .client(client)),
            WorkFolder(path: "/Users/me/Code/hybird/scratch"),
        ])
        let place = attribution.place(of: "/Users/me/Code/hybird/scratch/notes.md")
        #expect(place?.folder.name == "scratch" && place?.target == .client(client))
        #expect(attribution.place(of: "/Users/me/Code/other/x") == nil)
    }

    @Test func theInnermostLinkedFolderWinsWhateverItTargets() {
        let client = UUID()
        let attribution = Attribution(folders: [
            WorkFolder(path: "/Users/me/Code/hybird/ellie", target: .project(ellie)),
            WorkFolder(path: "/Users/me/Code/hybird", target: .client(client)),
            WorkFolder(path: "/Users/me/Code/hybird/ellie/vendor", target: .client(client)),
        ])
        func file(_ path: String) -> ActivityEvent {
            ActivityEvent(source: SourceID("x"), kind: .edit, start: t0, path: "/Users/me/Code/hybird/" + path)
        }
        #expect(attribution.target(for: file("ellie/src/app.ts")) == .project(ellie))
        #expect(attribution.target(for: file("site/index.html")) == .client(client))
        #expect(attribution.target(for: file("ellie/vendor/lib.js")) == .client(client))
    }

    @Test func commitsOnAWholeClientGoToTheProjectTheyNameElseTheClientsUsualOne() {
        let folder = WorkFolder(path: "/Users/me/Code/hybird", target: .client(hybirdClient))
        func commit(_ minute: Double, _ subject: String) -> ActivityEvent {
            ActivityEvent(
                source: SourceID("git"), kind: .commit, start: at(minute), title: subject, path: folder.path,
                hints: Hints(repository: "hybird"), occurrence: Occurrence(scope: "git", id: subject))
        }
        let recent = [TimeEntry(projectId: ellie, startedAt: at(-600))]
        let catalog = ProjectCatalog(projects: catalog.projects, clients: catalog.clients, recent: recent)
        let found = Review.uncovered(
            [commit(0, "Backfill the pipeline"), commit(500, "Fix a typo")], entries: [],
            attribution: Attribution(folders: [folder]), catalog: catalog, now: at(900))
        #expect(found.map(\.projectId) == [pipeline, ellie])
        // The same client starts the same project.
        #expect(catalog.project(for: .client(hybirdClient)) == ellie)
    }

    @Test func excludedAppsAndBankLikeSitesAreDropped() {
        let exclusions = Exclusions.defaults
        #expect(exclusions.excludes(focus(0, 1, app: "com.1password.1password")))
        var bank = focus(0, 1, app: "com.apple.Safari")
        bank.url = "https://particuliers.secure.lcl.banque.fr/"
        #expect(exclusions.excludes(bank))
        bank.url = "https://www.paypal.com/myaccount"
        #expect(exclusions.excludes(bank))
        bank.url = "https://notpaypal.com/"
        #expect(!exclusions.excludes(bank))
    }

    @Test func toolsFoldersAreNoise() {
        #expect(hybird.ignores("/Users/me/Code/hybird/.git/index"))
        #expect(hybird.ignores("/Users/me/Code/hybird/web/node_modules/react/index.js"))
        #expect(hybird.ignores("/Users/me/Code/hybird/.DS_Store"))
        #expect(hybird.ignores("/Users/me/Code/hybird-api/src/main.ts"))
        #expect(!hybird.ignores("/Users/me/Code/hybird/src/build-info.ts"))
    }

    @Test func hintsReadIssuesAndStripSecretsFromURLs() {
        #expect(HintReader.issue(in: "feat/ENG-142-onboarding") == "ENG-142")
        #expect(HintReader.issue(in: "https://github.com/mathis/ellie/pull/42/files") == "ellie#42")
        #expect(HintReader.issue(in: "UTF-8 is fine") == nil)
        #expect(
            HintReader.sanitized("https://user:pw@app.example.com/reset?token=abc#top")
                == "https://app.example.com/reset")
        #expect(HintReader.sanitized("file:///etc/passwd") == nil)
    }
}

@Suite struct FocusRecorderTests {
    @Test func aStretchEndsWhenSomethingElseComesToFrontOrAtTheLastInput() {
        var recorder = FocusRecorder<String>()
        #expect(recorder.show("Xcode", at: at(0), lastInput: at(0)) == nil)
        #expect(recorder.show("Xcode", at: at(1), lastInput: at(1)) == nil)
        let ended = recorder.show("Safari", at: at(3), lastInput: at(3))
        #expect(ended?.0 == "Xcode" && ended?.1 == DateInterval(start: at(0), end: at(3)))
        // Gone for twenty minutes before Mail came up: Safari ended a minute after the last input.
        let idle = recorder.show("Mail", at: at(30), lastInput: at(10))
        #expect(idle?.1 == DateInterval(start: at(3), end: at(11)))
    }

    @Test func longStretchesAreCutAndIdleOnesReportNothing() {
        var recorder = FocusRecorder<String>()
        _ = recorder.show("Xcode", at: at(0), lastInput: at(0))
        #expect(recorder.tick(at: at(4), lastInput: at(4)) == nil)
        #expect(recorder.tick(at: at(5), lastInput: at(5))?.1 == DateInterval(start: at(0), end: at(5)))
        #expect(recorder.tick(at: at(10), lastInput: at(4)) == nil)
    }
}

@Suite struct ReviewTests {
    @Test func uncoveredTimeLeavesOutSessions() {
        let entry = TimeEntry(projectId: UUID(), startedAt: at(30), endedAt: at(60))
        let gaps = Review.uncovered(DateInterval(start: at(0), end: at(120)), by: [entry])
        #expect(gaps == [DateInterval(start: at(0), end: at(30)), DateInterval(start: at(60), end: at(120))])
    }

    @Test func commitsBecomeSessionsWithTheKeysTheyAlwaysHad() {
        let commits = [0.0, 40, 70, 300].map { minute in
            ActivityEvent(
                source: SourceID("git"), kind: .commit, start: at(minute), title: "c\(Int(minute))",
                path: hybird.path, hints: Hints(repository: "hybird"), key: "git:h\(Int(minute))",
                occurrence: Occurrence(scope: "git", id: "h\(Int(minute))"))
        }
        let found = Review.uncovered(
            commits, entries: [], attribution: Attribution(folders: [hybird]), catalog: catalog, now: at(400))
        #expect(found.count == 2)
        #expect(found[0].interval == DateInterval(start: at(-30), end: at(70)))
        #expect(found[0].key == "git:h0…h70:\(Int(at(-30).timeIntervalSince1970))")
        #expect(found[0].projectId == ellie && found[0].count == 3 && found[0].place == "hybird")
        #expect(found[0].source == SourceID("git"))
    }

    @Test func meetingsKeepTheirKeyAndAreGuessedFromTheirTitle() {
        let meeting = ActivityEvent(
            source: SourceID("calendar"), kind: .meeting, start: at(0), end: at(60), title: "Ellie standup",
            key: "cal:ABC:\(Int(at(0).timeIntervalSince1970))", occurrence: Occurrence(scope: "cal", id: "ABC"))
        // Too short, or not over yet: the calendar rule lives here, not in the source.
        let brief = ActivityEvent(
            source: SourceID("calendar"), kind: .meeting, start: at(70), end: at(80), title: "Coffee",
            occurrence: Occurrence(scope: "cal", id: "B"))
        let running = ActivityEvent(
            source: SourceID("calendar"), kind: .meeting, start: at(80), end: at(120), title: "  Review  ",
            occurrence: Occurrence(scope: "cal", id: "C"))
        let found = Review.uncovered(
            [meeting, brief, running], entries: [], attribution: Attribution(), catalog: catalog, now: at(90))
        #expect(found.map(\.key) == ["cal:ABC:\(Int(at(0).timeIntervalSince1970))"])
        #expect(found.first?.projectId == ellie)
        let later = Review.uncovered(
            [running], entries: [], attribution: Attribution(), catalog: catalog, now: at(130))
        #expect(later.map(\.title) == ["Review"])
    }

    @Test func aTimerAcrossTheNightIsUnusual() {
        let running = TimeEntry(projectId: UUID(), startedAt: ISO8601.parse("2026-12-10T17:00:00Z")!)
        #expect(Review.isUnusuallyLong(running, history: [], day: paris, now: ISO8601.parse("2026-12-11T08:00:00Z")!))
        #expect(!Review.isUnusuallyLong(running, history: [], day: paris, now: ISO8601.parse("2026-12-10T18:00:00Z")!))
    }
}

@Suite struct SiteTests {
    @Test func aPastedAddressExcludesItsSite() {
        for text in ["https://www.mybank.com/login?x=1", " MyBank.com ", "mybank.com:443", "*.mybank.com"] {
            #expect(Exclusions.site(from: text) == "mybank.com")
        }
        #expect(Exclusions.site(from: "bank") == "bank")
        #expect(Exclusions.site(from: "https://") == nil)
        #expect(Exclusions.site(from: "my bank") == nil)
        // One saved before is read the same way.
        let saved = Exclusions(apps: [], domains: ["https://mybank.com/login"])
        #expect(saved.excludes(host: "www.mybank.com") && !saved.excludes(host: "notmybank.com"))
    }

    @Test func anArchivedProjectIsNeverStarted() {
        let archived = Project(id: UUID(), clientId: hybirdClient, name: "Old", archivedAt: t0)
        let catalog = ProjectCatalog(projects: catalog.projects + [archived], clients: catalog.clients, recent: [])
        #expect(catalog.project(for: .project(archived.id)) == nil)
        #expect(catalog.project(for: .project(ellie)) == ellie)
    }
}

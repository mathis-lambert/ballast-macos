import ActivityKit
import BallastCore
import Foundation
import GRDB
import Testing

@testable import ActivityStore

private let t0 = ISO8601.parse("2026-12-14T09:00:00Z")!

@Suite struct ActivityStoreTests {
    /// A database as the previous version left it: suggestions with a `source`, an observed log.
    private func legacyStore() throws -> LocalStore {
        let store = try LocalStore()
        try store.db.write { db in
            for (key, source, state) in [
                ("git:a…b:1", "commits", "accepted"), ("cal:E:2", "calendar", "dismissed"),
                ("idle:x:3", "idle", "pending"),
            ] {
                try db.execute(
                    sql: """
                        INSERT INTO suggestion (id, source, key, start, "end", projectId, title, detail, state, createdAt)
                        VALUES (?, ?, ?, ?, ?, NULL, 'Work', '', ?, ?)
                        """,
                    arguments: [UUID(), source, key, t0, t0.addingTimeInterval(3600), state, t0])
            }
            try db.execute(
                sql: "INSERT INTO observation (source, at, summary) VALUES ('commits', ?, 'ellie: 3 commits')",
                arguments: [t0])
        }
        return store
    }

    @Test func theMigrationKeepsEverySuggestionAndItsDecision() throws {
        let store = try legacyStore()
        let activity = try ActivityStore(store)
        let all = try store.db.read { try Suggestion.order(Column("key")).fetchAll($0) }
        #expect(all.map(\.kind) == [.uncovered, .uncovered, .idle])
        #expect(all.map(\.source) == [SourceID("calendar"), SourceID("git"), nil])
        #expect(all.map(\.state) == [.dismissed, .accepted, .pending])
        #expect(try activity.observations().map(\.source) == [SourceID("git")])
        // What was dismissed before stays dismissed: the same key is never proposed again.
        let again = Suggestion(
            kind: .uncovered, source: SourceID("calendar"), key: "cal:E:2", start: t0, end: t0, title: "Standup")
        let new = Suggestion(kind: .idle, key: "idle:new", start: t0, end: t0, title: "Work")
        #expect(try activity.propose([again, new]) == 1)
    }

    @Test func clearingForgetsEverythingButAcceptedSuggestions() throws {
        let store = try legacyStore()
        let activity = try ActivityStore(store)
        try activity.record([ActivityEvent(source: SourceID("appFocus"), kind: .focus, start: t0, end: t0 + 60)])
        try activity.clear()
        #expect(try activity.latestEvents(limit: 10).isEmpty)
        #expect(try activity.observations().isEmpty)
        #expect(try store.db.read { try Suggestion.fetchAll($0) }.map(\.state) == [.accepted])
    }

    @Test func eventsSeenAgainAreStoredOnceAndRetentionPurgesOldOnes() throws {
        let activity = try ActivityStore(try LocalStore())
        let folder = WorkFolder(path: "/Users/me/Code/ellie_app")
        let meeting = ActivityEvent(
            source: SourceID("calendar"), kind: .meeting, start: t0, end: t0 + 1800, title: "Standup", key: "cal:E:1")
        var renamed = meeting
        renamed.id = UUID()
        renamed.title = "Daily standup"
        try activity.record([meeting])
        try activity.record([renamed])
        try activity.record([renamed])
        let edit = ActivityEvent(
            source: SourceID("workFolder"), kind: .edit, start: t0 + 7200, path: "/Users/me/Code/ellie_app/src/a.ts")
        // "_" is a LIKE wildcard: a sibling folder must not count.
        let sibling = ActivityEvent(
            source: SourceID("workFolder"), kind: .edit, start: t0 + 9000, path: "/Users/me/Code/ellieXapp/b.ts")
        try activity.record([edit, sibling])
        #expect(try activity.events(in: DateInterval(start: t0, duration: 600)).map(\.title) == ["Daily standup"])
        #expect(try activity.events(in: DateInterval(start: t0, duration: 86_400), kinds: [.edit]).count == 2)
        #expect(try activity.lastActivity(in: [folder]) == [folder.path: t0 + 7200])
        try activity.purge(before: t0 + 3600)
        #expect(try activity.latestEvents(limit: 10).map(\.kind) == [.edit, .edit])
    }

    @Test func reviewWithdrawsWhatItNoLongerFinds() throws {
        let activity = try ActivityStore(try LocalStore())
        let git = SourceID("git")
        func work(_ key: String, _ source: SourceID, at start: Date = t0) -> Suggestion {
            Suggestion(
                kind: .uncovered, source: source, key: key, start: start, end: start + 3600, title: "Work")
        }
        let idle = Suggestion(kind: .idle, key: "idle", start: t0, end: t0 + 600, title: "Away")
        let old = work("old", git, at: t0 - 8 * 86_400)
        try activity.propose([work("git:a…b", git), work("cal", SourceID("calendar")), idle, old])
        #expect(try activity.reviewed([work("git:a…c", git)], sources: [git], since: t0 - 86_400))
        // The other source is off, the idle question isn't review's, and the old one is out of its window.
        #expect(Set(try activity.pendingSuggestions().map(\.key)) == ["git:a…c", "cal", "idle", "old"])
        #expect(try !activity.reviewed([work("git:a…c", git)], sources: [git], since: t0 - 86_400))
    }
}

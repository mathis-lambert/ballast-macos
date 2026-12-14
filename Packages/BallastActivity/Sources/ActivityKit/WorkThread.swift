import BallastCore
import Foundation

/// What ties sessions into one thread of work: the same issue, the same branch of a repository, the same
/// folder.
public struct ThreadHints: Sendable, Hashable {
    public var issues: Set<String> = []
    /// "repository@branch".
    public var branches: Set<String> = []
    public var repositories: Set<String> = []
    public var folders: Set<String> = []

    public init(
        issues: Set<String> = [], branches: Set<String> = [], repositories: Set<String> = [], folders: Set<String> = []
    ) {
        self.issues = issues
        self.branches = branches
        self.repositories = repositories
        self.folders = folders
    }

    /// What this Mac's events hint at; an issue also from a title or a page.
    public init(_ events: [ActivityEvent]) {
        for event in events {
            let hints = event.hints
            add(
                issue: hints.issue ?? HintReader.issue(in: event.title) ?? HintReader.issue(in: event.url),
                repository: hints.repository, branch: hints.branch, folder: hints.folder)
        }
    }

    /// What the connected services' events hint at.
    public init(_ events: [ConnectorEvent]) {
        for event in events {
            add(issue: event.hints.issue, repository: event.hints.repository, branch: event.hints.branch, folder: nil)
        }
    }

    /// One event's hints, normalised the same way whatever their origin: issues upper-cased, repositories by
    /// name ("mathis/ellie" and "ellie" alike), a branch only off the trunk.
    public mutating func add(issue: String?, repository: String?, branch: String?, folder: String?) {
        if let issue { issues.insert(issue.uppercased()) }
        if let repository {
            let name = HintReader.repositoryName(repository)
            repositories.insert(name)
            if let branch, !HintReader.trunks.contains(branch) { branches.insert("\(name)@\(branch)") }
        }
        if let folder { folders.insert(folder.lowercased()) }
    }

    public mutating func formUnion(_ other: ThreadHints) {
        issues.formUnion(other.issues)
        branches.formUnion(other.branches)
        repositories.formUnion(other.repositories)
        folders.formUnion(other.folders)
    }
}

/// An earlier session a new one may continue.
public struct EarlierSession: Sendable, Hashable {
    public var entryId: UUID
    public var title: String
    public var projectId: UUID
    public var end: Date
    public var hints: ThreadHints

    public init(entryId: UUID, title: String, projectId: UUID, end: Date, hints: ThreadHints) {
        self.entryId = entryId
        self.title = title
        self.projectId = projectId
        self.end = end
        self.hints = hints
    }
}

extension EarlierSession {
    /// The described sessions among `entries`, each with the hints of the `events` during it: one pass over
    /// events sorted by start, however many sessions.
    public static func sessions(_ entries: [TimeEntry], events: [ActivityEvent]) -> [EarlierSession] {
        let events = events.sorted { $0.start < $1.start }
        return entries.compactMap { entry in
            guard let end = entry.endedAt, !entry.title.isEmpty, entry.deletedAt == nil else { return nil }
            // The first event that may overlap: binary search on start, then walk while it starts before the end.
            var low = 0
            var high = events.count
            while low < high {
                let mid = (low + high) / 2
                if events[mid].start < entry.startedAt.addingTimeInterval(-maximumEvent) {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            var during: [ActivityEvent] = []
            var index = low
            while index < events.count, events[index].start < end {
                if events[index].end >= entry.startedAt { during.append(events[index]) }
                index += 1
            }
            return EarlierSession(
                entryId: entry.id, title: entry.title, projectId: entry.projectId, end: end,
                hints: ThreadHints(during))
        }
    }

    /// Events last at most this long (a stretch in front is cut every few minutes, a meeting a few hours).
    static let maximumEvent: TimeInterval = 12 * 3600
}

public enum WorkThread {
    /// The earlier session the current one most likely continues ("Started the onboarding flow" this morning,
    /// "Finished the onboarding flow" tonight): one sharing an issue or a branch, the strongest and then the most
    /// recent; nil when nothing ties them.
    public static func continued(
        by current: ThreadHints, projectId: UUID?, among earlier: [EarlierSession]
    ) -> EarlierSession? {
        let scored = earlier.filter { !$0.title.isEmpty }.map { session -> (EarlierSession, Int) in
            var score = 0
            if !session.hints.issues.isDisjoint(with: current.issues) { score += 3 }
            if !session.hints.branches.isDisjoint(with: current.branches) { score += 3 }
            if !session.hints.repositories.isDisjoint(with: current.repositories) { score += 1 }
            if !session.hints.folders.isDisjoint(with: current.folders) { score += 1 }
            if session.projectId == projectId { score += 1 }
            return (session, score)
        }
        return scored.filter { $0.1 >= 3 }.max { ($0.1, $0.0.end) < ($1.1, $1.0.end) }?.0
    }
}

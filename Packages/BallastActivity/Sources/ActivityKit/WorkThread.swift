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

    public init(_ events: [ActivityEvent]) {
        for event in events {
            let hints = event.hints
            if let issue = hints.issue ?? HintReader.issue(in: event.title) ?? HintReader.issue(in: event.url) {
                issues.insert(issue.uppercased())
            }
            if let repository = hints.repository?.lowercased() {
                repositories.insert(repository)
                if let branch = hints.branch, !["main", "master", "develop"].contains(branch) {
                    branches.insert("\(repository)@\(branch)")
                }
            }
            if let folder = hints.folder { folders.insert(folder.lowercased()) }
        }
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

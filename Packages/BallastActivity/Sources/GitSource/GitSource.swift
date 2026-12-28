import ActivityKit
import Foundation
import SourceSupport
import Synchronization

extension SourceID {
    public static let git = SourceID("git")
}

/// Your commits (the repository's `user.email`) in the work folders' git repositories (a folder itself, or
/// repositories up to two levels inside it, found when the source starts, so again when folders change): hash,
/// time, branch and subject, never the diff. Every ten minutes it looks at when each repository's refs last
/// moved, and runs git only when they did, for what is new since the last read (remembered across launches).
@MainActor
public final class GitSource: ActivitySource {
    public static let id = SourceID.git
    public static let permissions: [Permission] = []

    /// A repository and the work folder it is in (whose project it belongs to).
    struct Repository: Sendable {
        var path: String
        var folder: WorkFolder
        var name: String { URL(fileURLWithPath: path).lastPathComponent }
    }

    private let context: SourceContext
    private var continuation: AsyncStream<ActivityEvent>.Continuation?
    /// Found off the main actor at the first read.
    private var repositories: [Repository]?
    /// The newest commit read, per repository: the next read starts there.
    private var since: [String: Date]
    /// When each repository's refs last moved, at the last read.
    private var moved: [String: Date] = [:]
    private var heartbeat: Heartbeat?
    private var reading: Task<Void, Never>?
    private static let sinceKey = "activity.git.since"

    public init(context: SourceContext) {
        self.context = context
        let saved = UserDefaults.standard.dictionary(forKey: Self.sinceKey) as? [String: Double] ?? [:]
        since = saved.mapValues { Date(timeIntervalSince1970: $0) }
    }

    public func start() -> AsyncStream<ActivityEvent> {
        AsyncStream { continuation in
            self.continuation = continuation
            let read: @MainActor () -> Void = { [weak self] in
                guard let self, reading == nil else { return }
                reading = Task {
                    let oldest = Date.now.addingTimeInterval(-ActivityEngine.lookback)
                    if self.repositories == nil { self.repositories = await Self.discover(in: context.folders) }
                    let repositories = self.repositories ?? []
                    for repository in repositories {
                        let refs = await Self.lastMove(of: repository)
                        guard refs == nil || refs != moved[repository.path] else { continue }
                        moved[repository.path] = refs
                        let from = max(since[repository.path] ?? oldest, oldest)
                        let commits = await Self.commits(in: repository, since: from)
                        guard !Task.isCancelled else { return }
                        for commit in commits where !context.wasPaused(during: commit.interval) {
                            continuation.yield(commit)
                        }
                        since[repository.path] = commits.map(\.start).max().map { $0.addingTimeInterval(1) } ?? from
                    }
                    UserDefaults.standard.set(since.mapValues(\.timeIntervalSince1970), forKey: Self.sinceKey)
                    reading = nil
                }
            }
            read()
            heartbeat = Heartbeat(every: 10 * 60, read)
        }
    }

    public func stop() {
        heartbeat = nil
        reading?.cancel()
        continuation?.finish()
    }

    nonisolated static func discover(in folders: [WorkFolder]) async -> [Repository] {
        await Task.detached(priority: .utility) {
            var seen = Set<String>()
            return folders.flatMap { folder in
                RepositoryFinder.repositories(in: folder).compactMap { path in
                    seen.insert(path).inserted ? Repository(path: path, folder: folder) : nil
                }
            }
        }.value
    }

    /// When the repository's refs last moved (a commit, a fetch, a branch): its HEAD log, packed refs and branch
    /// folder. Nil when none can be read (a worktree): read every time then.
    nonisolated static func lastMove(of repository: Repository) async -> Date? {
        await Task.detached(priority: .utility) {
            let git = URL(fileURLWithPath: repository.path).appending(path: ".git")
            return ["logs/HEAD", "packed-refs", "refs/heads", "FETCH_HEAD"].compactMap { file in
                try? FileManager.default.attributesOfItem(atPath: git.appending(path: file).path)[.modificationDate]
                    as? Date
            }.max()
        }.value
    }

    /// The repository's `user.email`, read once per path. Without one no commit can be told as yours: none is read.
    nonisolated private static let emails = EmailCache()

    nonisolated static func commits(in repository: Repository, since: Date) async -> [ActivityEvent] {
        await Task.detached(priority: .utility) {
            let path = repository.path
            let email = emails.email(for: path) {
                git(["-C", path, "config", "user.email"]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !email.isEmpty else { return [] }
            let arguments = [
                "-C", path, "log", "--all", "--source", "--no-merges", "--since=\(Int(since.timeIntervalSince1970))",
                "--format=%H%x1f%ct%x1f%S%x1f%s", "--author=\(email)",
            ]
            return git(arguments).split(separator: "\n").compactMap { line -> ActivityEvent? in
                let parts = line.split(separator: "\u{1f}", maxSplits: 3, omittingEmptySubsequences: false)
                guard parts.count == 4, let seconds = TimeInterval(parts[1]) else { return nil }
                let branch = branchName(String(parts[2]))
                let subject = String(parts[3])
                let hash = String(parts[0])
                return ActivityEvent(
                    source: .git, kind: .commit, start: Date(timeIntervalSince1970: seconds), title: subject,
                    path: path,
                    hints: Hints(
                        repository: repository.name, branch: branch,
                        issue: HintReader.issue(in: branch) ?? HintReader.issue(in: subject),
                        folder: repository.folder.name),
                    key: "git:\(hash)", occurrence: Occurrence(scope: "git", id: hash))
            }
        }.value
    }

    /// "refs/heads/feat/x" or "refs/remotes/origin/feat/x" → "feat/x".
    nonisolated static func branchName(_ ref: String) -> String? {
        for prefix in ["refs/heads/", "refs/remotes/origin/"] where ref.hasPrefix(prefix) {
            return String(ref.dropFirst(prefix.count))
        }
        return nil
    }

    nonisolated private static func git(_ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

/// Emails per repository, read once from any thread.
private final class EmailCache: Sendable {
    private let emails = Mutex<[String: String]>([:])

    func email(for path: String, read: () -> String) -> String {
        if let known = emails.withLock({ $0[path] }) { return known }
        let email = read()
        if !email.isEmpty { emails.withLock { $0[path] = email } }
        return email
    }
}

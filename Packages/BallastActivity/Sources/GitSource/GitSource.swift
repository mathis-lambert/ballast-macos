import ActivityKit
import Foundation
import SourceSupport

extension SourceID {
    public static let git = SourceID("git")
}

/// Your commits (the repository's `user.email`) in the work folders that are git repositories: hash, time,
/// branch and subject, never the diff. Read every ten minutes, only what is new since the last read.
@MainActor
public final class GitSource: ActivitySource {
    public static let id = SourceID.git
    public static let permissions: [Permission] = []

    private let repositories: [WorkFolder]
    /// The newest commit read, per repository: the next read starts there.
    private var since: [String: Date] = [:]
    private var heartbeat: Heartbeat?
    private var reading: Task<Void, Never>?

    public init(context: SourceContext) {
        repositories = context.folders.filter {
            FileManager.default.fileExists(atPath: URL(fileURLWithPath: $0.path).appending(path: ".git").path)
        }
    }

    public func start() -> AsyncStream<ActivityEvent> {
        AsyncStream { continuation in
            let read: @MainActor () -> Void = { [weak self] in
                guard let self, reading == nil else { return }
                reading = Task {
                    for repository in repositories {
                        let from = since[repository.path] ?? .now.addingTimeInterval(-7 * 86_400)
                        let commits = await Self.commits(in: repository, since: from)
                        for commit in commits { continuation.yield(commit) }
                        since[repository.path] = commits.map(\.start).max().map { $0.addingTimeInterval(1) } ?? from
                    }
                    reading = nil
                }
            }
            read()
            heartbeat = Heartbeat(every: 10 * 60, read)
            continuation.onTermination = { _ in Task { @MainActor in self.stop() } }
        }
    }

    private func stop() {
        heartbeat?.stop()
        heartbeat = nil
        reading?.cancel()
    }

    nonisolated static func commits(in repository: WorkFolder, since: Date) async -> [ActivityEvent] {
        await Task.detached(priority: .utility) {
            let path = repository.path
            let email = git(["-C", path, "config", "user.email"]).trimmingCharacters(in: .whitespacesAndNewlines)
            var arguments = [
                "-C", path, "log", "--all", "--source", "--no-merges", "--since=\(Int(since.timeIntervalSince1970))",
                "--format=%H%x1f%ct%x1f%S%x1f%s",
            ]
            if !email.isEmpty { arguments.append("--author=\(email)") }
            return git(arguments).split(separator: "\n").compactMap { line -> ActivityEvent? in
                let parts = line.split(separator: "\u{1f}", maxSplits: 3, omittingEmptySubsequences: false)
                guard parts.count == 4, let seconds = TimeInterval(parts[1]) else { return nil }
                let branch = branchName(String(parts[2]))
                let subject = String(parts[3])
                return ActivityEvent(
                    source: .git, kind: .commit, start: Date(timeIntervalSince1970: seconds), title: subject,
                    path: path,
                    hints: Hints(
                        repository: repository.name, branch: branch,
                        issue: HintReader.issue(in: branch) ?? HintReader.issue(in: subject), folder: repository.name),
                    key: "git:\(parts[0])")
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

import ActivityKit
import Foundation
import SourceSupport

extension SourceID {
    public static let agentSessions = SourceID("agentSessions")
}

/// Coding agents' sessions in the work folders, from the logs Claude Code (`~/.claude/projects`) and Codex
/// (`~/.codex/sessions`) keep on this Mac: when the agent worked (`agent` events, a stretch each, with the first
/// request, the number of steps and the names of the files it wrote) and when you made a request or gave an
/// approval (`prompt` events, which feed the timer suggestions like any other work). Never code, diffs, tools'
/// output or transcripts.
///
/// Logs are read only from where the last read stopped (remembered across launches), when FSEvents says their
/// folders changed; a log never read before is read back a week at most. Sessions whose working directory is
/// outside the work folders are skipped, and nothing that happened during a pause is counted.
@MainActor
public final class AgentSessionSource: ActivitySource {
    public static let id = SourceID.agentSessions
    public static let permissions: [Permission] = []

    private let context: SourceContext
    private let scanner: AgentLogScanner
    private var state: AgentLogState
    /// Logs of sessions outside the work folders, for as long as the folders stay the same.
    private var ignored: Set<String> = []
    private var watch: FolderWatch?
    private var continuation: AsyncStream<ActivityEvent>.Continuation?
    private var reading: Task<Void, Never>?
    /// The logs changed again while they were being read.
    private var readAgain = false
    private static let stateKey = "activity.agentSessions"

    public init(context: SourceContext) {
        self.context = context
        scanner = .standard
        state = Self.loadState()
    }

    public func start() -> AsyncStream<ActivityEvent> {
        AsyncStream { continuation in
            self.continuation = continuation
            // Batched every 15 seconds: agents write constantly.
            let roots = [scanner.claudeRoot, scanner.codexRoot].map(\.path).filter {
                FileManager.default.fileExists(atPath: $0)
            }
            if !context.folders.isEmpty {
                watch = FolderWatch(roots, latency: 15, files: false) { [weak self] _ in self?.read() }
            }
            read()
        }
    }

    /// What was read is forgotten, and logs are read again only from now.
    public static func forget() {
        saveState(AgentLogState(notBefore: .now))
    }

    private func read() {
        guard !context.folders.isEmpty else { return }
        guard reading == nil else {
            readAgain = true
            return
        }
        let (scanner, state, ignored, context) = (scanner, state, ignored, context)
        reading = Task { [weak self] in
            let scan = await Task.detached(priority: .utility) {
                scanner.scan(state, ignored: ignored, context: context, source: .agentSessions, now: .now)
            }.value
            guard let self, !Task.isCancelled else { return }
            await self.report(scan.events)
            // Only once its events are handed over: stopped before that, the same lines are read again.
            guard !Task.isCancelled else { return }
            if scan.state != self.state { Self.saveState(scan.state) }
            self.state = scan.state
            self.ignored = scan.ignored
            self.reading = nil
            if self.readAgain {
                self.readAgain = false
                self.read()
            }
        }
    }

    /// Hands the events over with their repository and work folder.
    private func report(_ events: [ActivityEvent]) async {
        let folders = context.folders.innermostFirst
        var hints: [String: Hints] = [:]
        for var event in events {
            guard let cwd = event.path else { continue }
            if hints[cwd] == nil {
                hints[cwd] = await Repositories.shared.hints(forPath: cwd, folder: folders.place(of: cwd)?.folder.name)
            }
            event.hints = hints[cwd] ?? Hints()
            continuation?.yield(event)
        }
    }

    public func stop() {
        watch = nil
        reading?.cancel()
        reading = nil
        continuation?.finish()
        continuation = nil
    }

    // MARK: State

    private static func loadState() -> AgentLogState {
        UserDefaults.standard.data(forKey: stateKey).flatMap { try? JSONDecoder().decode(AgentLogState.self, from: $0) }
            ?? AgentLogState()
    }

    private static func saveState(_ state: AgentLogState) {
        UserDefaults.standard.set(try? JSONEncoder().encode(state), forKey: stateKey)
    }
}

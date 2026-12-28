import ActivityKit
import Foundation
import SourceSupport

extension SourceID {
    public static let workFolder = SourceID("workFolder")
}

/// Changes in the folders the user lists, from FSEvents: which files changed and when, never their content.
/// The system batches changes every few seconds; tools' own folders (`.git`, `node_modules`, builds) are left
/// out, and each folder reports at most once a minute.
@MainActor
public final class WorkFolderSource: ActivitySource {
    public static let id = SourceID.workFolder
    public static let permissions: [Permission] = []

    private let folders: [WorkFolder]
    private var watch: FolderWatch?
    private var continuation: AsyncStream<ActivityEvent>.Continuation?
    /// Changes waiting for their folder's minute to pass, and when each folder last reported.
    private var pending: [String: [String]] = [:]
    private var reported: [String: Date] = [:]
    private var flush: [String: Task<Void, Never>] = [:]
    private let interval: TimeInterval = 60

    public init(context: SourceContext) {
        // Innermost first: a change is batched with the innermost folder it is in, the place attribution reads.
        folders = context.folders.innermostFirst
    }

    public func start() -> AsyncStream<ActivityEvent> {
        AsyncStream { continuation in
            self.continuation = continuation
            watch = FolderWatch(folders.map(\.path), latency: 5, files: true) { [weak self] in self?.changed($0) }
        }
    }

    private func changed(_ paths: [String]) {
        for path in paths {
            guard let folder = folders.place(of: path)?.folder, !folder.ignores(path) else { continue }
            pending[folder.path, default: []].append(path)
        }
        for folder in folders where pending[folder.path] != nil && flush[folder.path] == nil {
            let wait = (reported[folder.path].map { interval - Date.now.timeIntervalSince($0) } ?? 0)
            flush[folder.path] = Task { [weak self] in
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard !Task.isCancelled else { return }
                self?.report(folder)
            }
        }
    }

    private func report(_ folder: WorkFolder) {
        flush[folder.path] = nil
        guard let paths = pending.removeValue(forKey: folder.path), let last = paths.last else { return }
        reported[folder.path] = .now
        let names = Array(Set(paths.map { URL(fileURLWithPath: $0).lastPathComponent })).sorted().prefix(3)
        let at = Date.now
        Task { [continuation] in
            let hints = await Repositories.shared.hints(forPath: folder.path, folder: folder.name)
            continuation?.yield(
                ActivityEvent(
                    source: Self.id, kind: .edit, start: at, title: names.joined(separator: ", "), path: last,
                    hints: hints))
        }
    }

    public func stop() {
        watch = nil
        for task in flush.values { task.cancel() }
        flush = [:]
        continuation?.finish()
        continuation = nil
    }
}

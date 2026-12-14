import ActivityKit
import AppKit
import SourceSupport

extension SourceID {
    public static let appFocus = SourceID("appFocus")
}

/// The app in front and for how long: its name and bundle identifier, from the workspace's notifications. No
/// polling: a heartbeat only cuts long stretches.
@MainActor
public final class AppFocusSource: ActivitySource {
    public static let id = SourceID.appFocus
    public static let permissions: [Permission] = []

    struct App: Equatable, Sendable {
        var bundleID: String
        var name: String
    }

    private let exclusions: Exclusions
    private var recorder = FocusRecorder<App>()
    private var frontmost: FrontmostApp?
    private var presence: Presence?
    private var heartbeat: Heartbeat?

    public init(context: SourceContext) {
        exclusions = context.exclusions
    }

    public func start() -> AsyncStream<ActivityEvent> {
        AsyncStream { continuation in
            let emit: ((App, DateInterval)?) -> Void = { ended in
                guard let (app, interval) = ended else { return }
                continuation.yield(
                    ActivityEvent(
                        source: Self.id, kind: .focus, start: interval.start, end: interval.end, app: app.bundleID,
                        appName: app.name))
            }
            frontmost = FrontmostApp { [weak self] running in
                guard let self else { return }
                emit(recorder.show(self.app(running), at: .now, lastInput: Input.lastInput()))
            }
            presence = Presence(
                away: { [weak self] _ in
                    guard let self else { return }
                    emit(recorder.show(nil, at: .now, lastInput: Input.lastInput()))
                },
                back: { [weak self] in
                    guard let self else { return }
                    emit(recorder.show(app(NSWorkspace.shared.frontmostApplication), at: .now, lastInput: .now))
                })
            heartbeat = Heartbeat(every: 60) { [weak self] in
                guard let self else { return }
                emit(recorder.tick(at: .now, lastInput: Input.lastInput()))
            }
            // Holds the source until it has let go of its observers.
            continuation.onTermination = { _ in Task { @MainActor in self.stop() } }
        }
    }

    private func app(_ running: NSRunningApplication?) -> App? {
        guard let running, !running.isBallast, let bundleID = running.bundleIdentifier,
            !exclusions.excludes(app: bundleID)
        else { return nil }
        return App(bundleID: bundleID, name: running.localizedName ?? bundleID)
    }

    private func stop() {
        frontmost?.stop()
        presence?.stop()
        heartbeat?.stop()
        frontmost = nil
        presence = nil
        heartbeat = nil
    }
}

import ActivityKit
import AppKit
import SourceSupport

extension SourceID {
    public static let appFocus = SourceID("appFocus")
}

/// The app in front and for how long: its name and bundle identifier, from the workspace's notifications. No
/// polling: an alarm only cuts a long stretch when it is due.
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
    private var emit: (App, DateInterval) -> Void = { _, _ in }
    private var frontmost: FrontmostApp?
    private var presence: Presence?
    private var cut: Alarm?

    public init(context: SourceContext) {
        exclusions = context.exclusions
    }

    public func start() -> AsyncStream<ActivityEvent> {
        AsyncStream { continuation in
            emit = { app, interval in
                continuation.yield(
                    ActivityEvent(
                        source: Self.id, kind: .focus, start: interval.start, end: interval.end, app: app.bundleID,
                        appName: app.name))
            }
            cut = Alarm { [weak self] in
                guard let self else { return }
                record(recorder.tick(at: .now, lastInput: Input.lastInput()))
            }
            frontmost = FrontmostApp { [weak self] running in
                guard let self else { return }
                record(recorder.show(app(running), at: .now, lastInput: Input.lastInput()))
            }
            presence = Presence(
                away: { [weak self] _ in
                    guard let self else { return }
                    record(recorder.show(nil, at: .now, lastInput: Input.lastInput()))
                },
                back: { [weak self] in
                    guard let self else { return }
                    record(recorder.show(app(NSWorkspace.shared.frontmostApplication), at: .now, lastInput: .now))
                })
            // Holds the source until it has let go of its observers.
            continuation.onTermination = { _ in Task { @MainActor in self.stop() } }
        }
    }

    /// Emits the stretch that ended and sets the alarm for the next cut.
    private func record(_ ended: (App, DateInterval)?) {
        if let (app, interval) = ended { emit(app, interval) }
        if let next = recorder.nextCut { cut?.set(at: next, tolerance: 30) } else { cut?.cancel() }
    }

    private func app(_ running: NSRunningApplication?) -> App? {
        guard let running, !running.isBallast, let bundleID = running.bundleIdentifier,
            !exclusions.excludes(app: bundleID)
        else { return nil }
        return App(bundleID: bundleID, name: running.localizedName ?? bundleID)
    }

    private func stop() {
        frontmost = nil
        presence = nil
        cut = nil
    }
}

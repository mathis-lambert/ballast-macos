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
    private var stretches: FocusStretches<App>?
    private var continuation: AsyncStream<ActivityEvent>.Continuation?
    private var frontmost: FrontmostApp?
    private var presence: Presence?

    public init(context: SourceContext) {
        exclusions = context.exclusions
    }

    public func start() -> AsyncStream<ActivityEvent> {
        AsyncStream { continuation in
            self.continuation = continuation
            let stretches = FocusStretches<App> { app, interval in
                continuation.yield(
                    ActivityEvent(
                        source: Self.id, kind: .focus, start: interval.start, end: interval.end, app: app.bundleID,
                        appName: app.name))
            }
            self.stretches = stretches
            frontmost = FrontmostApp { [weak self] in stretches.show(self?.app($0)) }
            presence = Presence(
                away: { _ in stretches.show(nil) },
                back: { [weak self] in
                    stretches.show(self?.app(NSWorkspace.shared.frontmostApplication), lastInput: .now)
                })
        }
    }

    private func app(_ running: NSRunningApplication?) -> App? {
        guard let running, !running.isBallast, let bundleID = running.bundleIdentifier,
            !exclusions.excludes(app: bundleID)
        else { return nil }
        return App(bundleID: bundleID, name: running.localizedName ?? bundleID)
    }

    public func stop() {
        frontmost = nil
        presence = nil
        stretches?.show(nil)
        stretches = nil
        continuation?.finish()
    }
}

import ActivityKit
import AppKit
import CoreGraphics

/// The last keyboard, mouse or trackpad input: when, never what.
public enum Input {
    public static func lastInput(now: Date = .now) -> Date {
        now.addingTimeInterval(-quietSeconds())
    }

    public static func quietSeconds() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }
}

/// Observes the app in front: calls `changed` at once with the current one, then on every switch.
@MainActor
public final class FrontmostApp {
    private var observer: NSObjectProtocol?

    public init(_ changed: @escaping @MainActor (NSRunningApplication?) -> Void) {
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { changed(app) }
        }
        changed(NSWorkspace.shared.frontmostApplication)
    }

    public func stop() {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
    }
}

/// Observes the user leaving and coming back: the screen locked or the Mac asleep.
@MainActor
public final class Presence {
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    public init(away: @escaping @MainActor (AwayReason) -> Void, back: @escaping @MainActor () -> Void) {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        let handlers: [(NotificationCenter, Notification.Name, @MainActor () -> Void)] = [
            (workspace, NSWorkspace.willSleepNotification, { away(.asleep) }),
            (workspace, NSWorkspace.didWakeNotification, back),
            (distributed, Notification.Name("com.apple.screenIsLocked"), { away(.screenLocked) }),
            (distributed, Notification.Name("com.apple.screenIsUnlocked"), back),
        ]
        observers = handlers.map { center, name, handler in
            (
                center,
                center.addObserver(forName: name, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { handler() }
                }
            )
        }
    }

    public func stop() {
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
    }
}

/// A repeating timer with a generous tolerance, so macOS can group its wake-ups with others.
@MainActor
public final class Heartbeat {
    private var timer: Timer?

    public init(every interval: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        let timer = Timer(timeInterval: interval, repeats: true) { _ in MainActor.assumeIsolated { action() } }
        timer.tolerance = interval / 4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }
}

extension NSRunningApplication {
    /// Ballast itself is not activity.
    public var isBallast: Bool { bundleIdentifier == Bundle.main.bundleIdentifier }
}

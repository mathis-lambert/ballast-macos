import ActivityKit
import AppKit
import ApplicationServices
import SourceSupport

extension SourceID {
    public static let windowTitle = SourceID("windowTitle")
}

/// The title of the window in front, and the document it shows when the app says (Xcode, Pages, TextEdit…),
/// through the Accessibility API. Event-driven: an observer on the app in front reports window and title
/// changes, read once things settle.
@MainActor
public final class WindowTitleSource: ActivitySource {
    public static let id = SourceID.windowTitle
    public static let permissions: [Permission] = [.accessibility]

    struct Window: Equatable, Sendable {
        var bundleID: String
        var appName: String
        var title: String
        var document: String?
    }

    private let context: SourceContext
    private var recorder = FocusRecorder<Window>()
    private var emit: ((Window, DateInterval)?) -> Void = { _ in }
    private var frontmost: FrontmostApp?
    private var presence: Presence?
    private var heartbeat: Heartbeat?
    private var app: NSRunningApplication?
    private var observer: AXObserver?
    private var window: AXUIElement?
    private var pendingRead: Task<Void, Never>?

    public init(context: SourceContext) {
        self.context = context
    }

    public func start() -> AsyncStream<ActivityEvent> {
        AsyncStream { continuation in
            emit = { [context] ended in
                guard let (window, interval) = ended else { return }
                let folder = window.document.flatMap { path in context.folders.first { $0.contains(path) } }
                var hints = window.document.map { HintReader.hints(forPath: $0, folder: folder?.name) } ?? Hints()
                hints.issue = hints.issue ?? HintReader.issue(in: window.title)
                continuation.yield(
                    ActivityEvent(
                        source: Self.id, kind: .focus, start: interval.start, end: interval.end, app: window.bundleID,
                        appName: window.appName, title: window.title, path: window.document, hints: hints))
            }
            frontmost = FrontmostApp { [weak self] in self?.observe($0) }
            presence = Presence(
                away: { [weak self] _ in self?.show(nil) },
                back: { [weak self] in self?.readSoon() })
            heartbeat = Heartbeat(every: 60) { [weak self] in
                guard let self else { return }
                emit(recorder.tick(at: .now, lastInput: Input.lastInput()))
            }
            // Holds the source until it has let go of its observers.
            continuation.onTermination = { _ in Task { @MainActor in self.stop() } }
        }
    }

    private func show(_ window: Window?) {
        emit(recorder.show(window, at: .now, lastInput: Input.lastInput()))
    }

    // MARK: Accessibility

    /// Watches the app now in front. Checked on every switch, so access granted later takes effect at once.
    private func observe(_ app: NSRunningApplication?) {
        unobserve()
        self.app = app
        guard let app, !app.isBallast, AXIsProcessTrusted(), let bundleID = app.bundleIdentifier,
            !context.exclusions.excludes(app: bundleID)
        else { return show(nil) }
        var created: AXObserver?
        guard AXObserverCreate(app.processIdentifier, Self.callback, &created) == .success, let observer = created
        else { return show(nil) }
        self.observer = observer
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.5)
        AXObserverAddNotification(
            observer, element, kAXFocusedWindowChangedNotification as CFString,
            Unmanaged.passUnretained(self).toOpaque())
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        readSoon(after: .zero)
    }

    private func unobserve() {
        pendingRead?.cancel()
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        window = nil
    }

    private static let callback: AXObserverCallback = { _, _, _, refcon in
        guard let refcon else { return }
        let source = Unmanaged<WindowTitleSource>.fromOpaque(refcon).takeUnretainedValue()
        MainActor.assumeIsolated { source.readSoon() }
    }

    /// Titles change in bursts (a page loading, "Edited"): read once they settle.
    private func readSoon(after delay: Duration = .seconds(1)) {
        pendingRead?.cancel()
        pendingRead = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.read()
        }
    }

    private func read() {
        guard let app, let observer, let bundleID = app.bundleIdentifier else { return }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        guard let focused: AXUIElement = attribute(element, kAXFocusedWindowAttribute) else { return show(nil) }
        if window.map({ !CFEqual($0, focused) }) ?? true {
            // Follow the focused window's title from now on.
            if let window {
                AXObserverRemoveNotification(observer, window, kAXTitleChangedNotification as CFString)
            }
            AXObserverAddNotification(
                observer, focused, kAXTitleChangedNotification as CFString,
                Unmanaged.passUnretained(self).toOpaque())
            window = focused
        }
        let title: String = attribute(focused, kAXTitleAttribute) ?? ""
        let document: String? = attribute(focused, kAXDocumentAttribute).flatMap { URL(string: $0)?.path }
        guard !title.isEmpty || document != nil else { return show(nil) }
        show(
            Window(
                bundleID: bundleID, appName: app.localizedName ?? bundleID, title: String(title.prefix(300)),
                document: document))
    }

    private func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    private func stop() {
        unobserve()
        show(nil)
        frontmost?.stop()
        presence?.stop()
        heartbeat?.stop()
        frontmost = nil
        presence = nil
        heartbeat = nil
    }
}

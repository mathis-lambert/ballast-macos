import ActivityKit
import AppKit
import ApplicationServices
import SourceSupport

extension SourceID {
    public static let windowTitle = SourceID("windowTitle")
}

/// The title of the window in front, and the document it shows when the app says (Xcode, Pages, TextEdit…),
/// through the Accessibility API. Event-driven: the focused window is followed and read once things settle.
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
    private var emit: (Window, DateInterval) -> Void = { _, _ in }
    private var frontmost: FrontmostApp?
    private var presence: Presence?
    private var focused: FocusedWindow?
    private var cut: Alarm?

    public init(context: SourceContext) {
        self.context = context
    }

    public func start() -> AsyncStream<ActivityEvent> {
        AsyncStream { continuation in
            let folders = context.folders.innermostFirst
            emit = { window, interval in
                // The repository behind a document is read off the main actor.
                Task {
                    let folder = window.document.flatMap(folders.place(of:))?.folder
                    var hints = Hints()
                    if let document = window.document {
                        hints = await Repositories.shared.hints(forPath: document, folder: folder?.name)
                    }
                    hints.issue = hints.issue ?? HintReader.issue(in: window.title)
                    continuation.yield(
                        ActivityEvent(
                            source: Self.id, kind: .focus, start: interval.start, end: interval.end,
                            app: window.bundleID, appName: window.appName, title: window.title, path: window.document,
                            hints: hints))
                }
            }
            cut = Alarm { [weak self] in
                guard let self else { return }
                record(recorder.tick(at: .now, lastInput: Input.lastInput()))
            }
            let focused = FocusedWindow { [weak self] app, window in self?.read(app, window) }
            self.focused = focused
            frontmost = FrontmostApp { [context] app in
                let followed = app.flatMap { app in
                    !app.isBallast && !context.exclusions.excludes(app: app.bundleIdentifier) ? app : nil
                }
                focused.follow(followed)
            }
            presence = Presence(away: { [weak self] _ in self?.show(nil) }, back: { focused.refresh() })
            // Holds the source until it has let go of its observers.
            continuation.onTermination = { _ in Task { @MainActor in self.stop() } }
        }
    }

    private func read(_ app: NSRunningApplication?, _ window: AXUIElement?) {
        guard let app, let window, let bundleID = app.bundleIdentifier else { return show(nil) }
        let title: String = FocusedWindow.attribute(window, kAXTitleAttribute) ?? ""
        let document: String? = FocusedWindow.attribute(window, kAXDocumentAttribute).flatMap { URL(string: $0)?.path }
        guard !title.isEmpty || document != nil else { return show(nil) }
        show(
            Window(
                bundleID: bundleID, appName: app.localizedName ?? bundleID, title: String(title.prefix(300)),
                document: document))
    }

    private func show(_ window: Window?) { record(recorder.show(window, at: .now, lastInput: Input.lastInput())) }

    /// Emits the stretch that ended and sets the alarm for the next cut.
    private func record(_ ended: (Window, DateInterval)?) {
        if let (window, interval) = ended { emit(window, interval) }
        if let next = recorder.nextCut { cut?.set(at: next, tolerance: 30) } else { cut?.cancel() }
    }

    private func stop() {
        show(nil)
        frontmost = nil
        presence = nil
        focused = nil
        cut = nil
    }
}

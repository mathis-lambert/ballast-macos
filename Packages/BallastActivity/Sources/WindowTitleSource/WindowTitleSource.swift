import ActivityKit
import AppKit
import ApplicationServices
import SourceSupport

extension SourceID {
    public static let windowTitle = SourceID("windowTitle")
}

/// The title of the window in front, and the document it shows when the app says (Xcode, Pages, TextEdit…),
/// through the Accessibility API. Never a browser's: `BrowserSource` reads those, and knows the site.
/// Event-driven: the focused window is followed and read once things settle.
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
    private var stretches: FocusStretches<Window>?
    private var continuation: AsyncStream<ActivityEvent>.Continuation?
    /// The last event on its way to the stream.
    private var sending: Task<Void, Never>?
    private var frontmost: FrontmostApp?
    private var presence: Presence?
    private var focused: FocusedWindow?

    public init(context: SourceContext) {
        self.context = context
    }

    public func start() -> AsyncStream<ActivityEvent> {
        AsyncStream { continuation in
            let folders = context.folders.innermostFirst
            self.continuation = continuation
            let stretches = FocusStretches<Window> { [weak self] window, interval in
                // The repository behind a document is read off the main actor; events stay in order.
                let previous = self?.sending
                self?.sending = Task {
                    await previous?.value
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
            self.stretches = stretches
            let focused = FocusedWindow { [weak self] app, window in self?.read(app, window) }
            self.focused = focused
            frontmost = FrontmostApp { [context] app in
                let followed = app.flatMap { app in
                    !app.isBallast && !context.exclusions.excludes(app: app.bundleIdentifier)
                        && !WebBrowsers.contain(app.bundleIdentifier ?? "") ? app : nil
                }
                focused.follow(followed)
            }
            presence = Presence(away: { _ in stretches.show(nil) }, back: { focused.refresh() })
        }
    }

    private func read(_ app: NSRunningApplication?, _ window: AXUIElement?) {
        guard let app, let window, let bundleID = app.bundleIdentifier else { return stretches?.show(nil) ?? () }
        let title: String = FocusedWindow.attribute(window, kAXTitleAttribute) ?? ""
        let document: String? = FocusedWindow.attribute(window, kAXDocumentAttribute).flatMap {
            URL(string: $0).flatMap { $0.isFileURL ? $0.path : nil }
        }
        guard !title.isEmpty || document != nil else { return stretches?.show(nil) ?? () }
        stretches?.show(
            Window(
                bundleID: bundleID, appName: app.localizedName ?? bundleID, title: String(title.prefix(300)),
                document: document))
    }

    public func stop() {
        frontmost = nil
        presence = nil
        focused = nil
        stretches?.show(nil)
        stretches = nil
        Task { [sending, continuation] in
            await sending?.value
            continuation?.finish()
        }
    }
}

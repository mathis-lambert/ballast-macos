import ActivityKit
import AppKit
import ApplicationServices
import Permissions
import SourceSupport

extension SourceID {
    public static let browser = SourceID("browser")
}

/// The front tab of Safari, Chrome, Arc, Brave or Edge: its address (without query or fragment) and title,
/// through Apple Events the user allowed per browser. Read when the tab may have changed: the browser coming to
/// the front, its window or its title changing (Accessibility, when allowed; else every 15 seconds while it is in
/// front). Never while the user is away; excluded sites are skipped, and private windows of Chrome, Brave, Edge
/// and Arc. Safari doesn't tell which of its windows are private: exclude Safari to keep them out.
@MainActor
public final class BrowserSource: ActivitySource {
    public static let id = SourceID.browser
    public static var permissions: [Permission] { Browser.all.map { .automation(bundleID: $0.bundleID) } }

    struct Tab: Equatable, Sendable {
        var bundleID: String
        var appName: String
        var url: String
        var title: String
    }

    private let exclusions: Exclusions
    private let runner = ScriptRunner()
    private var recorder = FocusRecorder<Tab>()
    private var emit: (Tab, DateInterval) -> Void = { _, _ in }
    private var frontmost: FrontmostApp?
    private var presence: Presence?
    private var focused: FocusedWindow?
    private var poll: Heartbeat?
    private var cut: Alarm?
    private var browser: (browser: Browser, name: String)?
    /// Browsers whose Apple Events the user allowed: asked once, again only when a script is refused.
    private var allowed: Set<String> = []
    private var reading = false
    /// A read was asked while one was running: run one more when it ends.
    private var readAgain = false

    public init(context: SourceContext) {
        exclusions = context.exclusions
    }

    public func start() -> AsyncStream<ActivityEvent> {
        AsyncStream { continuation in
            emit = { tab, interval in
                continuation.yield(
                    ActivityEvent(
                        source: Self.id, kind: .focus, start: interval.start, end: interval.end, app: tab.bundleID,
                        appName: tab.appName, title: tab.title, url: tab.url,
                        hints: Hints(issue: HintReader.issue(in: tab.title) ?? HintReader.issue(in: tab.url))))
            }
            cut = Alarm { [weak self] in
                guard let self else { return }
                record(recorder.tick(at: .now, lastInput: Input.lastInput()))
            }
            focused = FocusedWindow { [weak self] _, _ in self?.read() }
            frontmost = FrontmostApp { [weak self] in self?.frontmostChanged($0) }
            presence = Presence(away: { [weak self] _ in self?.show(nil) }, back: { [weak self] in self?.read() })
            continuation.onTermination = { _ in Task { @MainActor in self.stop() } }
        }
    }

    private func frontmostChanged(_ app: NSRunningApplication?) {
        let known = Browser.all.first { $0.bundleID == app?.bundleIdentifier }
        poll = nil
        guard let known, let app, !exclusions.excludes(app: known.bundleID) else {
            browser = nil
            focused?.follow(nil)
            return show(nil)
        }
        browser = (known, app.localizedName ?? known.bundleID)
        if AXIsProcessTrusted() {
            // Follows the window and its title: reads at once, then on each change.
            focused?.follow(app)
        } else {
            read()
            poll = Heartbeat(every: 15) { [weak self] in self?.read() }
        }
    }

    private func read() {
        guard let browser, Input.quietSeconds() < 60 else { return }
        guard !reading else {
            readAgain = true
            return
        }
        let bundleID = browser.browser.bundleID
        reading = true
        Task {
            defer {
                reading = false
                if readAgain {
                    readAgain = false
                    read()
                }
            }
            // Never prompt from here: the user allows each browser in Settings.
            if !allowed.contains(bundleID) {
                guard await Permissions.status(.automation(bundleID: bundleID)) == .granted else { return }
                allowed.insert(bundleID)
            }
            let answer = await runner.run(browser.browser)
            guard self.browser?.browser.bundleID == bundleID else { return }
            switch answer {
            case .refused:
                allowed.remove(bundleID)
                return show(nil)
            case .nothing:
                return show(nil)
            case .tab(let text):
                let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                guard let url = HintReader.sanitized(lines.first.map(String.init)),
                    URL(string: url)?.host().map({ !exclusions.excludes(host: $0) }) == true
                else { return show(nil) }
                let title = lines.count > 1 ? String(lines[1].prefix(300)) : ""
                show(Tab(bundleID: bundleID, appName: browser.name, url: url, title: title))
            }
        }
    }

    private func show(_ tab: Tab?) { record(recorder.show(tab, at: .now, lastInput: Input.lastInput())) }

    /// Emits the stretch that ended and sets the alarm for the next cut.
    private func record(_ ended: (Tab, DateInterval)?) {
        if let (tab, interval) = ended { emit(tab, interval) }
        if let next = recorder.nextCut { cut?.set(at: next, tolerance: 30) } else { cut?.cancel() }
    }

    private func stop() {
        show(nil)
        frontmost = nil
        presence = nil
        focused = nil
        poll = nil
        cut = nil
    }
}

/// Runs AppleScript on its own queue, never the main thread: a busy browser can take seconds to answer.
/// Scripts are compiled once, when their browser is first in front (compiling for a missing app would ask
/// where it is).
private final class ScriptRunner: @unchecked Sendable {
    enum Answer: Sendable {
        case tab(String)
        /// No window, a private window, or the browser didn't answer.
        case nothing
        /// The user took the permission back (errAEEventNotPermitted).
        case refused
    }

    private let queue = DispatchQueue(label: "fr.mathislambert.Ballast.browser", qos: .utility)
    /// Touched only on `queue`.
    private var compiled: [String: NSAppleScript] = [:]

    func run(_ browser: Browser) async -> Answer {
        await withCheckedContinuation { continuation in
            queue.async {
                let script = self.compiled[browser.bundleID] ?? NSAppleScript(source: browser.script)
                self.compiled[browser.bundleID] = script
                var error: NSDictionary?
                let result = script?.executeAndReturnError(&error).stringValue
                if let error {
                    let refused = (error[NSAppleScript.errorNumber] as? Int) == -1743
                    continuation.resume(returning: refused ? .refused : .nothing)
                } else {
                    continuation.resume(returning: result.map { $0.isEmpty ? .nothing : .tab($0) } ?? .nothing)
                }
            }
        }
    }
}

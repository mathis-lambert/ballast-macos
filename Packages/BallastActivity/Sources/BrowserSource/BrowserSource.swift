import ActivityKit
import AppKit
import Permissions
import SourceSupport

extension SourceID {
    public static let browser = SourceID("browser")
}

/// The front tab of Safari, Chrome, Arc, Brave or Edge: its address (without query or fragment) and title,
/// through Apple Events the user allowed per browser. Asked only while a browser is in front, every 15 seconds
/// at most; private windows and excluded sites are skipped.
@MainActor
public final class BrowserSource: ActivitySource {
    public static let id = SourceID.browser
    public static var permissions: [Permission] { adapters.map { .automation(bundleID: $0.bundleID) } }

    struct Tab: Equatable, Sendable {
        var bundleID: String
        var appName: String
        var url: String
        var title: String
    }

    private let exclusions: Exclusions
    private let runner = ScriptRunner()
    private var recorder = FocusRecorder<Tab>()
    private var emit: ((Tab, DateInterval)?) -> Void = { _ in }
    private var frontmost: FrontmostApp?
    private var presence: Presence?
    private var poll: Heartbeat?
    private var browser: (adapter: any BrowserAdapter, name: String)?
    private var reading = false

    public init(context: SourceContext) {
        exclusions = context.exclusions
    }

    public func start() -> AsyncStream<ActivityEvent> {
        AsyncStream { continuation in
            emit = { ended in
                guard let (tab, interval) = ended else { return }
                continuation.yield(
                    ActivityEvent(
                        source: Self.id, kind: .focus, start: interval.start, end: interval.end, app: tab.bundleID,
                        appName: tab.appName, title: tab.title, url: tab.url,
                        hints: Hints(issue: HintReader.issue(in: tab.title) ?? HintReader.issue(in: tab.url))))
            }
            frontmost = FrontmostApp { [weak self] in self?.frontmostChanged($0) }
            presence = Presence(away: { [weak self] _ in self?.show(nil) }, back: { [weak self] in self?.read() })
            continuation.onTermination = { _ in Task { @MainActor in self.stop() } }
        }
    }

    private func frontmostChanged(_ app: NSRunningApplication?) {
        let adapter = Self.adapters.first { $0.bundleID == app?.bundleIdentifier }
        browser = adapter.map { ($0, app?.localizedName ?? $0.bundleID) }
        poll?.stop()
        poll = nil
        guard adapter != nil, !exclusions.excludes(app: adapter!.bundleID) else { return show(nil) }
        read()
        poll = Heartbeat(every: 15) { [weak self] in self?.read() }
    }

    private func read() {
        guard let browser, !reading else { return }
        reading = true
        Task {
            defer { reading = false }
            // Never prompt from here: the user allows each browser in Settings.
            guard await Permissions.status(.automation(bundleID: browser.adapter.bundleID)) == .granted,
                let answer = await runner.run(browser.adapter),
                self.browser?.adapter.bundleID == browser.adapter.bundleID
            else { return }
            let lines = answer.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            guard let url = HintReader.sanitized(lines.first.map(String.init)),
                URL(string: url)?.host().map({ !exclusions.excludes(host: $0) }) == true
            else { return show(nil) }
            let title = lines.count > 1 ? String(lines[1].prefix(300)) : ""
            show(Tab(bundleID: browser.adapter.bundleID, appName: browser.name, url: url, title: title))
        }
    }

    /// A new tab ends the last one's stretch; the same tab still ends a long stretch (each poll is a tick).
    private func show(_ tab: Tab?) {
        let lastInput = Input.lastInput()
        if let ended = recorder.show(tab, at: .now, lastInput: lastInput) {
            emit(ended)
        } else {
            emit(recorder.tick(at: .now, lastInput: lastInput))
        }
    }

    private func stop() {
        show(nil)
        frontmost?.stop()
        presence?.stop()
        poll?.stop()
        frontmost = nil
        presence = nil
        poll = nil
    }
}

/// Runs AppleScript on its own queue, never the main thread: a busy browser can take seconds to answer.
/// Scripts are compiled once, when their browser is first in front (compiling for a missing app would ask
/// where it is).
private final class ScriptRunner: @unchecked Sendable {
    private let queue = DispatchQueue(label: "fr.mathislambert.Ballast.browser", qos: .utility)
    /// Touched only on `queue`.
    private var compiled: [String: NSAppleScript] = [:]

    func run(_ adapter: any BrowserAdapter) async -> String? {
        await withCheckedContinuation { continuation in
            queue.async {
                let script =
                    self.compiled[adapter.bundleID]
                    ?? NSAppleScript(source: "with timeout of 2 seconds\n\(adapter.script)\nend timeout")
                self.compiled[adapter.bundleID] = script
                var error: NSDictionary?
                let result = script?.executeAndReturnError(&error).stringValue
                continuation.resume(returning: error == nil && result?.isEmpty == false ? result : nil)
            }
        }
    }
}

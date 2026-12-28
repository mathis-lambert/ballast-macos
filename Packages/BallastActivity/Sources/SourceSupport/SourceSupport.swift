import ActivityKit
import AppKit
import CoreGraphics
import CoreServices

/// The last keyboard, mouse or trackpad input: when, never what.
public enum Input {
    public static func lastInput(now: Date = .now) -> Date {
        now.addingTimeInterval(-quietSeconds())
    }

    public static func quietSeconds() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }
}

/// Observes the app in front: calls `changed` at once with the current one, then on every switch. Releasing it
/// stops observing.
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

    isolated deinit {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }
}

/// Observes the user leaving and coming back: the screen locked or the Mac asleep. They are back once the Mac is
/// awake and unlocked, both. Releasing it stops observing.
@MainActor
public final class Presence {
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var reasons: Set<AwayReason> = []

    public init(away: @escaping @MainActor (AwayReason) -> Void, back: @escaping @MainActor () -> Void) {
        let leave: @MainActor (AwayReason) -> Void = { [weak self] reason in
            self?.reasons.insert(reason)
            away(reason)
        }
        let comeBack: @MainActor (AwayReason) -> Void = { [weak self] reason in
            self?.reasons.remove(reason)
            if self?.reasons.isEmpty == true { back() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        let handlers: [(NotificationCenter, Notification.Name, @MainActor () -> Void)] = [
            (workspace, NSWorkspace.willSleepNotification, { leave(.asleep) }),
            (workspace, NSWorkspace.didWakeNotification, { comeBack(.asleep) }),
            (distributed, Notification.Name("com.apple.screenIsLocked"), { leave(.screenLocked) }),
            (distributed, Notification.Name("com.apple.screenIsUnlocked"), { comeBack(.screenLocked) }),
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

    isolated deinit {
        for (center, observer) in observers { center.removeObserver(observer) }
    }
}

/// A repeating timer with a generous tolerance, so macOS can group its wake-ups with others. Releasing it stops
/// it.
@MainActor
public final class Heartbeat {
    private let timer: Timer

    public init(every interval: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        timer = Timer(timeInterval: interval, repeats: true) { _ in MainActor.assumeIsolated { action() } }
        timer.tolerance = interval / 4
        RunLoop.main.add(timer, forMode: .common)
    }

    isolated deinit { timer.invalidate() }
}

/// A one-shot timer that can be set again: wakes the Mac only when something is due, never to check that
/// nothing is. Releasing it cancels it.
@MainActor
public final class Alarm {
    private let action: @MainActor () -> Void
    private var timer: Timer?

    public init(_ action: @escaping @MainActor () -> Void) {
        self.action = action
    }

    /// Fires once at `date` (replacing what was set), give or take `tolerance`.
    public func set(at date: Date, tolerance: TimeInterval = 10) {
        timer?.invalidate()
        let timer = Timer(fire: max(date, .now), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.timer = nil
                self?.action()
            }
        }
        timer.tolerance = tolerance
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    public func cancel() {
        timer?.invalidate()
        timer = nil
    }

    isolated deinit { timer?.invalidate() }
}

/// Follows the focused window of an app through the Accessibility API: calls `changed` once things settle (a
/// second after the last change: titles change in bursts while a page loads) when the app in front, its focused
/// window or that window's title changed. Every call to the app has a half-second timeout, so a hung app never
/// blocks the main thread. Releasing it stops observing.
@MainActor
public final class FocusedWindow {
    /// The app followed and its focused window (nil: none, or no Accessibility access).
    public typealias Changed = @MainActor (NSRunningApplication?, AXUIElement?) -> Void

    private let changed: Changed
    private var app: NSRunningApplication?
    private var element: AXUIElement?
    private var observer: AXObserver?
    private var window: AXUIElement?
    private var pending: Task<Void, Never>?

    public init(_ changed: @escaping Changed) {
        self.changed = changed
    }

    /// Follows `app` from now on (nil: none). Checked on every switch, so access granted later takes effect at
    /// once.
    public func follow(_ app: NSRunningApplication?) {
        unobserve()
        self.app = app
        guard let app, AXIsProcessTrusted() else { return changed(app, nil) }
        var created: AXObserver?
        guard AXObserverCreate(app.processIdentifier, Self.callback, &created) == .success, let observer = created
        else { return changed(app, nil) }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.5)
        self.element = element
        self.observer = observer
        AXObserverAddNotification(
            observer, element, kAXFocusedWindowChangedNotification as CFString,
            Unmanaged.passUnretained(self).toOpaque())
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        read(after: .zero)
    }

    /// Reads again soon (the user is back).
    public func refresh() { read(after: .seconds(1)) }

    /// An attribute of an element, or nil.
    public static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    private static let callback: AXObserverCallback = { _, _, _, refcon in
        guard let refcon else { return }
        let window = Unmanaged<FocusedWindow>.fromOpaque(refcon).takeUnretainedValue()
        MainActor.assumeIsolated { window.read(after: .seconds(1)) }
    }

    private func read(after delay: Duration) {
        pending?.cancel()
        pending = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            self?.read()
        }
    }

    private func read() {
        guard let app, let element, let observer else { return }
        guard let focused: AXUIElement = Self.attribute(element, kAXFocusedWindowAttribute) else {
            return changed(app, nil)
        }
        if window.map({ !CFEqual($0, focused) }) ?? true {
            // Follow the focused window's title from now on.
            if let window { AXObserverRemoveNotification(observer, window, kAXTitleChangedNotification as CFString) }
            AXUIElementSetMessagingTimeout(focused, 0.5)
            AXObserverAddNotification(
                observer, focused, kAXTitleChangedNotification as CFString,
                Unmanaged.passUnretained(self).toOpaque())
            window = focused
        }
        changed(app, focused)
    }

    private func unobserve() {
        pending?.cancel()
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        element = nil
        window = nil
    }

    isolated deinit { unobserve() }
}

/// The repository holding a path and the branch checked out, read from `.git` without running git, off the main
/// actor. Which folder is a repository's root is remembered per folder; the branch is read each time (it moves).
public actor Repositories {
    public static let shared = Repositories()

    /// Folder → its repository's root, or nil when it is in none.
    private var roots: [String: String?] = [:]

    /// Hints for a file or folder: the repository, its branch and an issue in the branch, and its work folder.
    public func hints(forPath path: String, folder: String?) -> Hints {
        guard let root = root(containing: path) else { return Hints(folder: folder) }
        let branch = Self.branch(at: URL(fileURLWithPath: root).appending(path: ".git"))
        return Hints(
            repository: URL(fileURLWithPath: root).lastPathComponent, branch: branch,
            issue: HintReader.issue(in: branch), folder: folder)
    }

    private func root(containing path: String) -> String? {
        if roots.count > 2000 { roots = [:] }
        var visited: [String] = []
        var folder = URL(fileURLWithPath: path)
        var found: String?
        while folder.path != "/" {
            if let known = roots[folder.path] {
                found = known
                break
            }
            visited.append(folder.path)
            if FileManager.default.fileExists(atPath: folder.appending(path: ".git").path) {
                found = folder.path
                break
            }
            folder.deleteLastPathComponent()
        }
        for path in visited { roots[path] = .some(found) }
        return found
    }

    private static func branch(at git: URL) -> String? {
        var head = git.appending(path: "HEAD")
        // A worktree: `.git` is a file pointing at the real git folder.
        if let pointer = try? String(contentsOf: git, encoding: .utf8), pointer.hasPrefix("gitdir: ") {
            let target = pointer.dropFirst(8).trimmingCharacters(in: .whitespacesAndNewlines)
            head = URL(fileURLWithPath: target, relativeTo: git.deletingLastPathComponent()).appending(path: "HEAD")
        }
        guard let content = try? String(contentsOf: head, encoding: .utf8) else { return nil }
        let line = content.trimmingCharacters(in: .whitespacesAndNewlines)
        return line.hasPrefix("ref: refs/heads/") ? String(line.dropFirst(16)) : nil
    }
}

/// Finds the git repositories of a work folder: the folder itself, or folders up to two levels down ("~/Code"
/// holding "hybird-api" and "clients/ellie"). Tools' folders (`node_modules`, builds) and hidden ones are skipped,
/// and nothing inside a repository is searched further.
public enum RepositoryFinder {
    public static func repositories(in folder: WorkFolder, depth: Int = 2) -> [String] {
        let manager = FileManager.default
        func isRepository(_ path: String) -> Bool {
            manager.fileExists(atPath: URL(fileURLWithPath: path).appending(path: ".git").path)
        }
        func search(_ path: String, level: Int) -> [String] {
            if isRepository(path) { return [path] }
            guard level < depth, let names = try? manager.contentsOfDirectory(atPath: path) else { return [] }
            return names.sorted().flatMap { name -> [String] in
                let child = URL(fileURLWithPath: path).appending(path: name).path
                var isFolder: ObjCBool = false
                guard !name.hasPrefix("."), !folder.ignores(child),
                    manager.fileExists(atPath: child, isDirectory: &isFolder), isFolder.boolValue
                else { return [] }
                return search(child, level: level + 1)
            }
        }
        return search(folder.path, level: 0)
    }
}

/// The stretches of what is in front, for the sources that follow it: emits each when it ends, and a long one
/// every few minutes, on an alarm set for when it is due.
@MainActor
public final class FocusStretches<Subject: Equatable & Sendable> {
    private var recorder = FocusRecorder<Subject>()
    private let emit: (Subject, DateInterval) -> Void
    private var cut: Alarm?

    public init(_ emit: @escaping (Subject, DateInterval) -> Void) {
        self.emit = emit
        cut = Alarm { [weak self] in
            guard let self else { return }
            record(recorder.tick(at: .now, lastInput: Input.lastInput()))
        }
    }

    /// `subject` is in front from now on (nil: nothing).
    public func show(_ subject: Subject?, lastInput: Date = Input.lastInput()) {
        record(recorder.show(subject, at: .now, lastInput: lastInput))
    }

    private func record(_ ended: (Subject, DateInterval)?) {
        if let (subject, interval) = ended { emit(subject, interval) }
        if let since = recorder.current?.since {
            cut?.set(at: since.addingTimeInterval(recorder.cut), tolerance: 30)
        } else {
            cut?.cancel()
        }
    }
}

/// Follows changes in folders through FSEvents, batched every `latency` seconds. Releasing it stops it.
@MainActor
public final class FolderWatch {
    private let changed: @MainActor ([String]) -> Void
    private var stream: FSEventStreamRef?

    /// `files`: reports the files created, removed, renamed or modified (never by Ballast); else the folders in
    /// which something changed.
    public init(_ paths: [String], latency: TimeInterval, files: Bool, changed: @escaping @MainActor ([String]) -> Void)
    {
        self.changed = changed
        guard !paths.isEmpty else { return }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil,
            copyDescription: nil)
        let flags =
            kFSEventStreamCreateFlagUseCFTypes
            | (files ? kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagIgnoreSelf : 0)
        stream = FSEventStreamCreate(
            nil, files ? Self.filesCallback : Self.foldersCallback, &context, paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, FSEventStreamCreateFlags(flags))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    private static let foldersCallback: FSEventStreamCallback = { _, info, _, paths, _, _ in
        FolderWatch.report(info, FolderWatch.strings(paths))
    }

    private static let filesCallback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
        let relevant = FSEventStreamEventFlags(
            kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
                | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemModified)
        let paths = FolderWatch.strings(paths)
        FolderWatch.report(
            info, (0..<min(count, paths.count)).filter { flags[$0] & relevant != 0 }.map { paths[$0] })
    }

    nonisolated private static func strings(_ paths: UnsafeMutableRawPointer) -> [String] {
        (unsafeBitCast(paths, to: NSArray.self) as? [String]) ?? []
    }

    nonisolated private static func report(_ info: UnsafeMutableRawPointer?, _ paths: [String]) {
        guard let info else { return }
        let watch = Unmanaged<FolderWatch>.fromOpaque(info).takeUnretainedValue()
        MainActor.assumeIsolated { watch.changed(paths) }
    }

    isolated deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}

/// The web browsers: their windows show sites, and only `BrowserSource` knows which, to leave the excluded ones
/// and private windows out.
public enum WebBrowsers {
    private static let known: Set<String> = [
        "com.apple.safari", "com.apple.safaritechnologypreview", "com.google.chrome", "com.google.chrome.beta",
        "com.google.chrome.dev", "com.google.chrome.canary", "org.chromium.chromium", "company.thebrowser.browser",
        "company.thebrowser.dia", "com.brave.browser", "com.brave.browser.beta", "com.brave.browser.nightly",
        "com.microsoft.edgemac", "com.microsoft.edgemac.beta", "com.microsoft.edgemac.dev", "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly", "app.zen-browser.zen", "com.vivaldi.vivaldi",
        "com.operasoftware.opera", "com.operasoftware.operagx", "com.duckduckgo.macos.browser", "com.kagi.kagimacos",
        "org.torproject.torbrowser", "net.waterfox.waterfox", "io.gitlab.librewolf-community", "net.imput.helium",
        "ai.perplexity.comet", "com.openai.atlas",
    ]

    /// Whether the app is one: a known one, or the one that opens links on this Mac.
    @MainActor public static func contain(_ bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        if known.contains(id) { return true }
        guard let opener = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!) else {
            return false
        }
        return Bundle(url: opener)?.bundleIdentifier?.lowercased() == id
    }
}

extension NSRunningApplication {
    /// Ballast itself is not activity.
    public var isBallast: Bool { bundleIdentifier == Bundle.main.bundleIdentifier }
}

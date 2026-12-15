import Foundation

/// Names a source of activity ("appFocus", "git"…). Each source module declares its own; the core knows none.
public struct SourceID: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
}

/// What a source observed, the same each time it sees it again: `scope` names the kind of thing ("git", "cal"),
/// `id` the thing (a commit's hash, a calendar event). Review builds its suggestion keys from it, so it never
/// reads a source's own formats.
public struct Occurrence: Codable, Sendable, Hashable {
    public var scope: String
    public var id: String

    public init(scope: String, id: String) {
        self.scope = scope
        self.id = id
    }
}

/// Why the user was away from the Mac.
public enum AwayReason: String, Codable, Sendable {
    /// No keyboard, mouse or trackpad input.
    case noInput
    case screenLocked
    case asleep
}

/// What an event hints at, for attribution and for linking sessions into one thread of work.
public struct Hints: Codable, Sendable, Hashable {
    /// The repository's name (its folder), e.g. "ballast-macos".
    public var repository: String?
    public var branch: String?
    /// An issue key ("ENG-142") or reference ("ballast#42").
    public var issue: String?
    /// The work folder's name.
    public var folder: String?
    public var away: AwayReason?

    public init(
        repository: String? = nil, branch: String? = nil, issue: String? = nil, folder: String? = nil,
        away: AwayReason? = nil
    ) {
        self.repository = repository
        self.branch = branch
        self.issue = issue
        self.folder = folder
        self.away = away
    }
}

/// One thing a source saw. An interval (an app in front, a meeting, time away) or an instant (files changed,
/// a commit: `end == start`). Raw events stay on this Mac.
public struct ActivityEvent: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// An app, a window or a browser tab in front.
        case focus
        /// Files changed in a work folder.
        case edit
        case commit
        /// A calendar event.
        case meeting
        /// No input, the screen locked or the Mac asleep; sent when the user is back.
        case away
        /// A coding agent (Claude Code, Codex) working on its own, from a request to its last step before a pause.
        /// The title condenses what was asked and done (never code, diffs or transcripts).
        case agent
        /// You in an agent's session: a request or an approval, with a short window around it.
        case prompt
    }

    public var id: UUID
    public var source: SourceID
    public var kind: Kind
    public var start: Date
    public var end: Date
    /// The app's bundle identifier and name.
    public var app: String?
    public var appName: String?
    /// A window title, a tab title, a commit subject, an event title.
    public var title: String?
    /// A web page, without its query or fragment.
    public var url: String?
    /// A file or folder on this Mac.
    public var path: String?
    public var hints: Hints
    /// Identifies the event when a source reads it again (a commit, a calendar event): stored once.
    public var key: String?
    /// What was observed, for suggestions that rest on it.
    public var occurrence: Occurrence?

    public init(
        id: UUID = UUID(), source: SourceID, kind: Kind, start: Date, end: Date? = nil, app: String? = nil,
        appName: String? = nil, title: String? = nil, url: String? = nil, path: String? = nil, hints: Hints = Hints(),
        key: String? = nil, occurrence: Occurrence? = nil
    ) {
        self.id = id
        self.source = source
        self.kind = kind
        self.start = start
        self.end = max(end ?? start, start)
        self.app = app
        self.appName = appName
        self.title = title
        self.url = url
        self.path = path
        self.hints = hints
        self.key = key
        self.occurrence = occurrence
    }

    public var interval: DateInterval { DateInterval(start: start, end: end) }
    public var duration: TimeInterval { end.timeIntervalSince(start) }
    public var host: String? { url.flatMap { URL(string: $0)?.host()?.lowercased() } }
}

/// What a source needs to read activity: macOS asks the user for each.
public enum Permission: Hashable, Sendable {
    /// Window titles (the Accessibility API).
    case accessibility
    /// Sending Apple Events to an app, here a browser for its current tab.
    case automation(bundleID: String)
    case calendars
    /// Suggestions delivered while the panel is closed.
    case notifications
}

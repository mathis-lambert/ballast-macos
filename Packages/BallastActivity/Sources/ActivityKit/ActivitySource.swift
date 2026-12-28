import Foundation

/// What every source is given when it starts: the work folders it may watch, what it must never read, and when
/// the user paused tracking (a source that reads logs after the fact skips what happened then).
public struct SourceContext: Sendable, Equatable {
    public var folders: [WorkFolder]
    public var exclusions: Exclusions
    public var pauses: [DateInterval]

    public init(folders: [WorkFolder] = [], exclusions: Exclusions = .defaults, pauses: [DateInterval] = []) {
        self.folders = folders
        self.exclusions = exclusions
        self.pauses = pauses
    }

    /// Whether tracking was paused at some point of `interval`.
    public func wasPaused(during interval: DateInterval) -> Bool { pauses.contains { $0.intersects(interval) } }
}

/// A source of activity: one module each (app in front, window titles, browser tabs, work folders, commits,
/// calendar, idle). It reads from `start()` to `stop()`, once.
@MainActor
public protocol ActivitySource: AnyObject {
    static var id: SourceID { get }
    /// What macOS must allow before it can read anything.
    static var permissions: [Permission] { get }
    init(context: SourceContext)
    func start() -> AsyncStream<ActivityEvent>
    /// Releases the observers, hands over what is still held (the stretch in front) and ends the stream: whoever
    /// iterates it gets everything read until now.
    func stop()
    /// Forgets what the source remembers between launches (where it stopped reading), when the user clears
    /// what was recorded: what came before is never read again.
    static func forget()
}

extension ActivitySource {
    public static func forget() {}
}

/// The sources the app offers, with what the interface says about them. Adding a source is adding a module and
/// registering it here.
@MainActor
public struct SourceRegistry {
    public struct Entry: Identifiable {
        public let id: SourceID
        public let permissions: [Permission]
        /// What it is and what it reads, in the user's language.
        public let title: String
        public let detail: String
        public let symbol: String
        /// A project tint name ("coral"), for what it suggests.
        public let tint: String?
        let factory: (SourceContext) -> any ActivitySource
        let forgetting: () -> Void
        let wording: ((Review.Uncovered) -> (title: String, detail: String))?

        public func make(_ context: SourceContext) -> any ActivitySource { factory(context) }

        /// See `ActivitySource.forget()`.
        public func forget() { forgetting() }

        /// The title and detail of a suggestion resting on this source's events.
        public func words(for work: Review.Uncovered) -> (title: String, detail: String) {
            wording?(work) ?? (work.title, title)
        }
    }

    public private(set) var entries: [Entry] = []

    public init() {}

    /// `words` titles and details what Review finds in the source's events (calendar events, commits).
    public mutating func register<Source: ActivitySource>(
        _ type: Source.Type, title: String, detail: String, symbol: String, tint: String? = nil,
        words: ((Review.Uncovered) -> (title: String, detail: String))? = nil
    ) {
        precondition(!entries.contains { $0.id == Source.id }, "\(Source.id) is registered twice")
        entries.append(
            Entry(
                id: Source.id, permissions: Source.permissions, title: title, detail: detail, symbol: symbol,
                tint: tint, factory: { Source(context: $0) }, forgetting: { Source.forget() }, wording: words))
    }

    public func entry(_ id: SourceID) -> Entry? { entries.first { $0.id == id } }
}

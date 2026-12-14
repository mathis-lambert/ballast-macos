import Foundation

/// What every source is given when it starts: the work folders it may watch and what it must never read.
public struct SourceContext: Sendable, Equatable {
    public var folders: [WorkFolder]
    public var exclusions: Exclusions

    public init(folders: [WorkFolder] = [], exclusions: Exclusions = .defaults) {
        self.folders = folders
        self.exclusions = exclusions
    }
}

/// A source of activity: one module each (app in front, window titles, browser tabs, work folders, commits,
/// calendar, idle). It reads only while its stream is iterated: cancelling the task that iterates the stream
/// stops it and releases its observers.
@MainActor
public protocol ActivitySource: AnyObject {
    static var id: SourceID { get }
    /// What macOS must allow before it can read anything.
    static var permissions: [Permission] { get }
    init(context: SourceContext)
    func start() -> AsyncStream<ActivityEvent>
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
        let factory: (SourceContext) -> any ActivitySource

        public func make(_ context: SourceContext) -> any ActivitySource { factory(context) }
    }

    public private(set) var entries: [Entry] = []

    public init() {}

    public mutating func register<Source: ActivitySource>(
        _ type: Source.Type, title: String, detail: String, symbol: String
    ) {
        precondition(!entries.contains { $0.id == Source.id }, "\(Source.id) is registered twice")
        entries.append(
            Entry(
                id: Source.id, permissions: Source.permissions, title: title, detail: detail, symbol: symbol,
                factory: { Source(context: $0) }))
    }

    public func entry(_ id: SourceID) -> Entry? { entries.first { $0.id == id } }
}

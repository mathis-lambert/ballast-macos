import BallastCore
import Foundation

/// A stretch of work without a timer: activity events less than `spanGap` apart, cut by time away.
public struct WorkSpan: Sendable, Hashable {
    public var start: Date
    public var lastActivity: Date
    /// Seconds of activity attributed to each target (a client or a project), and when each was first seen. A
    /// client's and one of its projects' evidence count apart: the attribution already picked the most specific.
    public var seconds: [Target: TimeInterval] = [:]
    public var firstSeen: [Target: Date] = [:]
    /// Targets with files changed or a commit in their linked folder: enough to propose a start at once.
    public var edited: Set<Target> = []
    /// The linked folder each target's activity happened in.
    public var folders: [Target: String] = [:]

    public var duration: TimeInterval { lastActivity.timeIntervalSince(start) }

    /// The target with the most evidence.
    public var dominant: Target? {
        seconds.max { ($0.value, Self.order($1.key)) < ($1.value, Self.order($0.key)) }?.key ?? edited.first
    }

    private static func order(_ target: Target) -> String {
        switch target {
        case .client(let id): "c" + id.uuidString
        case .project(let id): "p" + id.uuidString
        }
    }
}

/// A timer the engine proposes to start, from `since`, on a project or a client (the app picks which of the
/// client's projects).
public struct StartProposal: Sendable, Hashable {
    public var target: Target?
    public var since: Date
    /// The work folder the activity happened in, if any.
    public var folder: String?

    public init(target: Target?, since: Date, folder: String?) {
        self.target = target
        self.since = since
        self.folder = folder
    }

    public var projectId: UUID? { target?.projectId }
    public var clientId: UUID? { target?.clientId }
}

/// What the engine asks the user.
public enum Proposal: Sendable, Hashable {
    /// Activity on a linked client or project and no timer: start it from when the activity began.
    case start(StartProposal)
    /// Work for a while without a timer: start one from when it began.
    case untracked(StartProposal)
    /// Away while the timer ran: a suggestion ready to store (its key dedupes it), but for the words.
    case idle(Suggestion, reason: AwayReason)
    /// The running timer is unusually long: asked once per working day (by its key).
    case longTimer(Suggestion)
}

/// The rules on live activity, pure and deterministic: everything it needs comes in, proposals come out.
public struct ActivityEngine: Sendable {
    public struct Configuration: Sendable, Equatable {
        /// Activity further apart starts a new span.
        public var spanGap: TimeInterval = 10 * 60
        /// Attributed activity seen before a start is proposed, unless files changed in the linked folder.
        public var startEvidence: TimeInterval = 2 * 60
        /// Work without a timer before a reminder; nil: never.
        public var untrackedAfter: TimeInterval? = 45 * 60
        /// Time away while the timer runs worth a question.
        public var idleThreshold: TimeInterval = 10 * 60
        /// How long "Not now" holds a proposal back.
        public var notNow: TimeInterval = 2 * 3600
        /// After a timer stops, how long its project's activity proposes nothing.
        public var afterStop: TimeInterval = 30 * 60
        public var proposesStarts = true
        public var asksAboutLongTimers = true
        /// A shorter session gets no proposed description.
        public var describesAfter: TimeInterval = 5 * 60
        /// Review looks for uncovered work this often when something new was recorded, and at least every
        /// `reviewsAtLeastEvery` (a meeting ends with nothing new recorded).
        public var reviewsEvery: TimeInterval = 15 * 60
        public var reviewsAtLeastEvery: TimeInterval = 3600

        public init() {}
    }

    /// How far back activity is read and reviewed (calendar, commits, earlier sessions).
    public static let lookback: TimeInterval = 7 * 86_400

    /// The state of the app the rules read.
    public struct Context: Sendable {
        public var running: TimeEntry?
        public var attribution: Attribution
        /// Recent sessions: the usual length of a session.
        public var history: [TimeEntry]
        public var day: WorkingDay

        public init(running: TimeEntry?, attribution: Attribution, history: [TimeEntry], day: WorkingDay) {
            self.running = running
            self.attribution = attribution
            self.history = history
            self.day = day
        }
    }

    public var configuration: Configuration
    public private(set) var span: WorkSpan?
    private var proposed: Set<Target> = []
    private var reminded = false
    /// Proposals held back until a date, by target (nil: the untracked reminder).
    private var heldBack: [Target?: Date] = [:]

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// Takes one event in; returns what to ask.
    public mutating func ingest(_ event: ActivityEvent, context: Context, now: Date) -> [Proposal] {
        switch event.kind {
        case .away:
            var proposals: [Proposal] = []
            if let running = context.running, event.start > running.startedAt,
                event.duration >= configuration.idleThreshold
            {
                let suggestion = Suggestion(
                    kind: .idle, key: "idle:\(running.id):\(Int(event.start.timeIntervalSince1970))",
                    start: event.start, end: event.end, projectId: running.projectId, title: running.title)
                proposals.append(.idle(suggestion, reason: event.hints.away ?? .noInput))
            }
            if event.duration >= configuration.spanGap { endSpan() }
            return proposals
        case .meeting:
            return []
        case .focus, .edit, .commit:
            guard context.running == nil else {
                // Tracked time is no span: a new one begins after the timer stops.
                endSpan()
                return []
            }
            record(event, attribution: context.attribution)
            return evaluate(now: now)
        }
    }

    /// Runs the rules that depend on time passing: the long timer, the end of a span.
    public mutating func tick(context: Context, now: Date) -> [Proposal] {
        if let span, now.timeIntervalSince(span.lastActivity) > configuration.spanGap { endSpan() }
        guard let running = context.running else { return evaluate(now: now) }
        endSpan()
        guard configuration.asksAboutLongTimers,
            Review.isUnusuallyLong(running, history: context.history, day: context.day, now: now)
        else { return [] }
        return [
            .longTimer(
                Suggestion(
                    kind: .longTimer, key: "long:\(running.id):\(context.day.day(of: now))", start: running.startedAt,
                    end: now, projectId: running.projectId, title: running.title))
        ]
    }

    /// "Not now": the same proposal waits `notNow`.
    public mutating func holdBack(_ proposal: StartProposal, untracked: Bool, now: Date) {
        heldBack[untracked ? nil : proposal.target] = now.addingTimeInterval(configuration.notNow)
    }

    /// A timer stopped: activity on its project, or on its client as a whole, proposes nothing for a while.
    public mutating func timerStopped(projectId: UUID, clientId: UUID?, at date: Date) {
        for target in [Target.project(projectId)] + (clientId.map { [.client($0)] } ?? []) {
            heldBack[target] = max(heldBack[target] ?? .distantPast, date.addingTimeInterval(configuration.afterStop))
        }
    }

    // MARK: Rules

    private mutating func record(_ event: ActivityEvent, attribution: Attribution) {
        if span == nil || event.start.timeIntervalSince(span!.lastActivity) > configuration.spanGap {
            span = WorkSpan(start: event.start, lastActivity: event.end)
            proposed = []
            reminded = false
        }
        span!.lastActivity = max(span!.lastActivity, event.end)
        guard let target = attribution.target(for: event) else { return }
        span!.seconds[target, default: 0] += event.duration
        span!.firstSeen[target] = min(span!.firstSeen[target] ?? event.start, event.start)
        if let folder = attribution.folder(for: event), folder.target == target {
            span!.folders[target] = folder.name
            if event.kind != .focus { span!.edited.insert(target) }
        }
    }

    private mutating func evaluate(now: Date) -> [Proposal] {
        guard let span else { return [] }
        var proposals: [Proposal] = []
        if configuration.proposesStarts {
            let ready = span.firstSeen.keys.filter { target in
                !proposed.contains(target) && !isHeldBack(target, now: now)
                    && (span.edited.contains(target)
                        || span.seconds[target, default: 0] >= configuration.startEvidence)
            }
            // One at a time: the target with the most evidence.
            if let target = ready.max(by: { span.seconds[$0, default: 0] < span.seconds[$1, default: 0] }) {
                proposed.insert(target)
                proposals.append(.start(proposal(target, since: span.firstSeen[target]!)))
            }
        }
        if let after = configuration.untrackedAfter, !reminded, span.duration >= after, !isHeldBack(nil, now: now) {
            reminded = true
            proposals.append(.untracked(proposal(span.dominant, since: span.start)))
        }
        return proposals
    }

    private func proposal(_ target: Target?, since: Date) -> StartProposal {
        StartProposal(target: target, since: since, folder: target.flatMap { span?.folders[$0] })
    }

    private func isHeldBack(_ target: Target?, now: Date) -> Bool { (heldBack[target] ?? .distantPast) > now }

    private mutating func endSpan() {
        span = nil
        proposed = []
        reminded = false
    }
}

import BallastCore
import Foundation

/// A stretch of work without a timer: activity events less than `spanGap` apart, cut by time away.
public struct WorkSpan: Sendable, Hashable {
    public var start: Date
    public var lastActivity: Date
    /// Seconds of activity attributed to each project, and when each was first seen.
    public var seconds: [UUID: TimeInterval] = [:]
    public var firstSeen: [UUID: Date] = [:]
    /// Projects with files changed or a commit in their linked folder: enough to propose a start at once.
    public var edited: Set<UUID> = []
    /// The linked folder each project's activity happened in.
    public var folders: [UUID: String] = [:]

    public var duration: TimeInterval { lastActivity.timeIntervalSince(start) }

    /// The project with the most evidence.
    public var dominant: UUID? {
        seconds.max { ($0.value, $1.key.uuidString) < ($1.value, $0.key.uuidString) }?.key ?? edited.first
    }
}

/// A timer the engine proposes to start, from `since`.
public struct StartProposal: Sendable, Hashable {
    public var projectId: UUID?
    public var since: Date
    /// The work folder the activity happened in, if any.
    public var folder: String?

    public init(projectId: UUID?, since: Date, folder: String?) {
        self.projectId = projectId
        self.since = since
        self.folder = folder
    }
}

/// What the engine asks the user.
public enum Proposal: Sendable, Hashable {
    /// Activity on a linked project and no timer: start it from when the activity began.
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
    private var proposed: Set<UUID> = []
    private var reminded = false
    /// Proposals held back until a date, by project (nil: the untracked reminder).
    private var heldBack: [UUID?: Date] = [:]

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
        heldBack[untracked ? nil : proposal.projectId] = now.addingTimeInterval(configuration.notNow)
    }

    /// A timer stopped: activity on its project proposes nothing for a while.
    public mutating func timerStopped(projectId: UUID, at date: Date) {
        heldBack[projectId] = max(heldBack[projectId] ?? .distantPast, date.addingTimeInterval(configuration.afterStop))
    }

    // MARK: Rules

    private mutating func record(_ event: ActivityEvent, attribution: Attribution) {
        if span == nil || event.start.timeIntervalSince(span!.lastActivity) > configuration.spanGap {
            span = WorkSpan(start: event.start, lastActivity: event.end)
            proposed = []
            reminded = false
        }
        span!.lastActivity = max(span!.lastActivity, event.end)
        guard let project = attribution.project(for: event) else { return }
        span!.seconds[project, default: 0] += event.duration
        span!.firstSeen[project] = min(span!.firstSeen[project] ?? event.start, event.start)
        if let folder = attribution.folder(for: event), folder.projectId == project {
            span!.folders[project] = folder.name
            if event.kind != .focus { span!.edited.insert(project) }
        }
    }

    private mutating func evaluate(now: Date) -> [Proposal] {
        guard let span else { return [] }
        var proposals: [Proposal] = []
        if configuration.proposesStarts {
            let ready = span.firstSeen.keys.filter { project in
                !proposed.contains(project) && !isHeldBack(project, now: now)
                    && (span.edited.contains(project)
                        || span.seconds[project, default: 0] >= configuration.startEvidence)
            }
            // One at a time: the project with the most evidence.
            if let project = ready.max(by: { span.seconds[$0, default: 0] < span.seconds[$1, default: 0] }) {
                proposed.insert(project)
                proposals.append(.start(proposal(project, since: span.firstSeen[project]!)))
            }
        }
        if let after = configuration.untrackedAfter, !reminded, span.duration >= after, !isHeldBack(nil, now: now) {
            reminded = true
            proposals.append(.untracked(proposal(span.dominant, since: span.start)))
        }
        return proposals
    }

    private func proposal(_ project: UUID?, since: Date) -> StartProposal {
        StartProposal(projectId: project, since: since, folder: project.flatMap { span?.folders[$0] })
    }

    private func isHeldBack(_ project: UUID?, now: Date) -> Bool { (heldBack[project] ?? .distantPast) > now }

    private mutating func endSpan() {
        span = nil
        proposed = []
        reminded = false
    }
}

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

    /// The target with the most evidence (the smaller target on a tie, so the answer never varies).
    public var dominant: Target? {
        seconds.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? edited.min()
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
        /// A file changed or a commit made this long after the last input isn't your work: an agent's, a tool's.
        public var presence: TimeInterval = 2 * 60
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
        /// The last keyboard, mouse or trackpad input.
        public var lastInput: Date
        /// A project's client: a client and its projects are one family, proposed and held back together.
        public var clientOf: @Sendable (UUID) -> UUID?

        public init(
            running: TimeEntry?, attribution: Attribution, history: [TimeEntry], day: WorkingDay,
            lastInput: Date = .distantFuture, clientOf: @escaping @Sendable (UUID) -> UUID? = { _ in nil }
        ) {
            self.running = running
            self.attribution = attribution
            self.history = history
            self.day = day
            self.lastInput = lastInput
            self.clientOf = clientOf
        }

        /// The family a target belongs to: its client, else the project alone (a project whose client isn't known).
        func family(_ target: Target) -> Target {
            switch target {
            case .client: target
            case .project(let id): clientOf(id).map { .client($0) } ?? target
            }
        }
    }

    public var configuration: Configuration
    public private(set) var span: WorkSpan?
    /// What this span proposed, by family: a family is proposed once, but a project may still replace its client.
    private var proposed: [Target: Target] = [:]
    private var reminded = false
    /// Proposals held back until a date, by family (nil: the untracked reminder).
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
        case .meeting, .agent:
            // An agent working alone is not you at work: it never proposes a timer.
            return []
        case .focus, .edit, .commit, .prompt:
            guard context.running == nil else {
                // Tracked time is no span: a new one begins after the timer stops.
                endSpan()
                return []
            }
            // Read after the fact (a log or a history read late): past work, not work going on.
            guard now.timeIntervalSince(event.end) <= configuration.spanGap else { return [] }
            if event.kind == .edit || event.kind == .commit,
                event.start.timeIntervalSince(context.lastInput) > configuration.presence
            {
                return []
            }
            record(event, attribution: context.attribution)
            return evaluate(context: context, now: now)
        }
    }

    /// Runs the rules that depend on time passing: the long timer, the end of a span.
    public mutating func tick(context: Context, now: Date) -> [Proposal] {
        if let span, now.timeIntervalSince(span.lastActivity) > configuration.spanGap { endSpan() }
        guard let running = context.running else { return evaluate(context: context, now: now) }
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

    /// "Not now": the same proposal, and any other of its family, waits `notNow`.
    public mutating func holdBack(_ proposal: StartProposal, untracked: Bool, now: Date) {
        // The family it was proposed for (it is the latest proposal of that family).
        let family = proposal.target.map { target in proposed.first { $0.value == target }?.key ?? target }
        heldBack[untracked ? nil : family] = now.addingTimeInterval(configuration.notNow)
    }

    /// A timer stopped: activity on its project's family (its client, the client's other projects) proposes
    /// nothing for a while. The project is held too, should its client be unknown here.
    public mutating func timerStopped(projectId: UUID, clientId: UUID?, at date: Date) {
        for key in [Target.project(projectId)] + (clientId.map { [Target.client($0)] } ?? []) {
            heldBack[key] = max(heldBack[key] ?? .distantPast, date.addingTimeInterval(configuration.afterStop))
        }
    }

    // MARK: Rules

    private mutating func record(_ event: ActivityEvent, attribution: Attribution) {
        if span == nil || event.start.timeIntervalSince(span!.lastActivity) > configuration.spanGap {
            span = WorkSpan(start: event.start, lastActivity: event.end)
            proposed = [:]
            reminded = false
        }
        span!.lastActivity = max(span!.lastActivity, event.end)
        let attributed = attribution.attribute(event)
        guard let target = attributed.target else { return }
        span!.seconds[target, default: 0] += event.duration
        span!.firstSeen[target] = min(span!.firstSeen[target] ?? event.start, event.start)
        if let place = attributed.place, place.target == target {
            span!.folders[target] = place.folder.name
            if event.kind != .focus { span!.edited.insert(target) }
        }
    }

    private mutating func evaluate(context: Context, now: Date) -> [Proposal] {
        guard let span else { return [] }
        var proposals: [Proposal] = []
        if configuration.proposesStarts {
            let ready = span.firstSeen.keys.filter { target in
                let family = context.family(target)
                return !isHeldBack(family, now: now) && !isHeldBack(target, now: now)
                    && (span.edited.contains(target)
                        || span.seconds[target, default: 0] >= configuration.startEvidence)
                    // Once per family; a project may replace its client's proposal, never the reverse.
                    && (proposed[family] == nil || (proposed[family] == family && target != family))
            }
            // In each family the most specific (a project over its client, then the most evidence); one at a
            // time, the family's pick with the most evidence.
            let evidence = { (target: Target) in span.seconds[target, default: 0] }
            let picks = Dictionary(grouping: ready, by: context.family).values.compactMap { members in
                // A project's family is its client: a target that isn't its own family is the more specific.
                let specificity = { (target: Target) in target == context.family(target) ? 0 : 1 }
                return members.max { a, b in (specificity(a), evidence(a), b) < (specificity(b), evidence(b), a) }
            }
            if let target = picks.max(by: { (evidence($0), $1) < (evidence($1), $0) }) {
                proposed[context.family(target)] = target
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
        proposed = [:]
        reminded = false
    }
}

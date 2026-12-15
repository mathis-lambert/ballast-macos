import BallastCore
import Foundation

/// Time spent by coding agents, counted once: sessions running side by side cover the same minutes, so their
/// lengths are never added up (that counts the same time several times over). Intervals are merged instead, and
/// what you did in the sessions (`ActivityEvent.Kind.prompt`) is taken out of the time the agents worked alone.
public enum AgentTime {
    /// One agent's day: the time it worked, merged across its sessions, and the part of it you weren't in any
    /// session.
    public struct Lane: Sendable, Hashable, Identifiable {
        /// "Claude Code", "Codex".
        public var agent: String
        public var worked: TimeInterval
        public var alone: TimeInterval
        public var id: String { agent }

        public init(agent: String, worked: TimeInterval, alone: TimeInterval) {
            self.agent = agent
            self.worked = worked
            self.alone = alone
        }
    }

    /// A lane per agent that worked at least `minimum` within `window`, the busiest first.
    public static func lanes(_ events: [ActivityEvent], in window: DateInterval, minimum: TimeInterval = 60)
        -> [Lane]
    {
        let yours = union(events.filter { $0.kind == .prompt }.compactMap { clip($0.interval, to: window) })
        let byAgent = Dictionary(grouping: events.filter { $0.kind == .agent }) { $0.appName ?? $0.source.rawValue }
        return byAgent.compactMap { agent, events -> Lane? in
            let worked = union(events.compactMap { clip($0.interval, to: window) })
            let total = total(worked)
            guard total >= minimum else { return nil }
            return Lane(agent: agent, worked: total, alone: self.total(subtracting(yours, from: worked)))
        }
        .sorted { ($0.worked, $1.agent) > ($1.worked, $0.agent) }
    }

    /// Time the agents worked alone on one project: merged across agents and sessions, without the minutes you
    /// were in a session or recording your own work. Sent to the server as a session of `kind: .agent`.
    public struct Piece: Sendable, Hashable {
        public var projectId: UUID
        public var interval: DateInterval
        /// "Claude Code", "Codex": the session's title.
        public var agents: [String]

        public init(projectId: UUID, interval: DateInterval, agents: [String]) {
            self.projectId = projectId
            self.interval = interval
            self.agents = agents
        }

        public var title: String { agents.joined(separator: ", ") }
    }

    /// The pieces of `window` that ended before `settled` (later ones may still grow) and last `minimum` at
    /// least. `yours` is your own recorded work; `project` attributes an agent event (nil: not client work).
    public static func pieces(
        _ events: [ActivityEvent], in window: DateInterval, yours: [DateInterval], settled: Date,
        minimum: TimeInterval = 120, project: (ActivityEvent) -> UUID?
    ) -> [Piece] {
        let you = union(
            (events.filter { $0.kind == .prompt }.map(\.interval) + yours).compactMap { clip($0, to: window) })
        var byProject: [UUID: [ActivityEvent]] = [:]
        for event in events where event.kind == .agent {
            if let id = project(event) { byProject[id, default: []].append(event) }
        }
        return byProject.flatMap { projectId, events -> [Piece] in
            let worked = union(events.compactMap { clip($0.interval, to: window) })
            return subtracting(you, from: worked)
                .filter { $0.end <= settled && $0.duration >= minimum }
                .map { piece in
                    let agents = Set(
                        events.filter { $0.interval.intersects(piece) }.map { $0.appName ?? $0.source.rawValue })
                    return Piece(projectId: projectId, interval: piece, agents: agents.sorted())
                }
        }
        .sorted { ($0.interval.start, $0.projectId.uuidString) < ($1.interval.start, $1.projectId.uuidString) }
    }

    /// The writes that make the agent sessions already recorded (`existing`, `kind: .agent`) match `pieces`. A
    /// session a statement holds is left as it is, and its time is not recorded twice. A recorded session that
    /// overlaps a piece becomes it (pieces grow and merge as stretches come in); the others overlapping the same
    /// piece are absorbed and deleted. A session no piece overlaps is never touched: clearing activity on this
    /// Mac doesn't delete time from the server.
    public static func reconcile(_ pieces: [Piece], existing: [TimeEntry]) -> (save: [TimeEntry], delete: [TimeEntry]) {
        let held = existing.filter(\.isHeld)
        var open = existing.filter { !$0.isHeld && $0.endedAt != nil }
        var save: [TimeEntry] = []
        var delete: [TimeEntry] = []
        for piece in pieces {
            let kept = held.filter { $0.projectId == piece.projectId }.compactMap(\.interval)
            for part in subtracting(kept, from: [piece.interval]) where part.duration >= 60 {
                let overlapping = open.filter {
                    $0.projectId == piece.projectId && $0.interval?.intersects(part) == true
                }
                open.removeAll { entry in overlapping.contains { $0.id == entry.id } }
                if var entry = overlapping.first {
                    delete += overlapping.dropFirst()
                    if entry.startedAt != part.start || entry.endedAt != part.end || entry.title != piece.title {
                        entry.startedAt = part.start
                        entry.endedAt = part.end
                        entry.title = piece.title
                        save.append(entry)
                    }
                } else {
                    save.append(
                        TimeEntry(
                            projectId: piece.projectId, kind: .agent, title: piece.title, startedAt: part.start,
                            endedAt: part.end))
                }
            }
        }
        return (save, delete)
    }

    /// The same time as `intervals`, each minute once: overlapping or touching intervals joined, in order.
    public static func union(_ intervals: [DateInterval]) -> [DateInterval] {
        var merged: [DateInterval] = []
        for interval in intervals.sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, interval.start <= last.end {
                merged[merged.count - 1] = DateInterval(start: last.start, end: max(last.end, interval.end))
            } else {
                merged.append(interval)
            }
        }
        return merged
    }

    /// The parts of `intervals` that none of `removed` covers.
    public static func subtracting(_ removed: [DateInterval], from intervals: [DateInterval]) -> [DateInterval] {
        let removed = union(removed)
        return union(intervals).flatMap { interval -> [DateInterval] in
            var pieces: [DateInterval] = []
            var start = interval.start
            for cut in removed where cut.end > start && cut.start < interval.end {
                if cut.start > start { pieces.append(DateInterval(start: start, end: cut.start)) }
                start = max(start, cut.end)
            }
            if start < interval.end { pieces.append(DateInterval(start: start, end: interval.end)) }
            return pieces
        }
    }

    public static func total(_ intervals: [DateInterval]) -> TimeInterval {
        union(intervals).reduce(0) { $0 + $1.duration }
    }

    static func clip(_ interval: DateInterval, to window: DateInterval) -> DateInterval? {
        let start = max(interval.start, window.start)
        let end = min(interval.end, window.end)
        return end > start ? DateInterval(start: start, end: end) : nil
    }
}

extension TimeEntry {
    /// From start to end, nil while it runs.
    var interval: DateInterval? { endedAt.map { DateInterval(start: startedAt, end: max($0, startedAt)) } }
}

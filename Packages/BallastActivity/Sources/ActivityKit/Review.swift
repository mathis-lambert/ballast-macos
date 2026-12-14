import BallastCore
import Foundation

/// The rules behind what waits for review: calendar events and commits no session covers, and timers that run
/// unusually long. Keys come from each event's `occurrence`: no source format is read here.
public enum Review {
    /// Work no session covers, before it becomes a `Suggestion` (the source's registry entry words it).
    public struct Uncovered: Sendable, Hashable {
        /// The source whose events it rests on.
        public var source: SourceID
        public var key: String
        public var interval: DateInterval
        public var projectId: UUID?
        public var title: String
        /// How many events it rests on (commits).
        public var count: Int
        /// The repository, for commits.
        public var place: String?

        /// The suggestion it becomes, worded by the caller.
        public func suggestion(title: String, detail: String) -> Suggestion {
            Suggestion(
                kind: .uncovered, source: source, key: key, start: interval.start, end: interval.end,
                projectId: projectId, title: title, detail: detail)
        }
    }

    /// A meeting worth reviewing: timed, at least this long, and over.
    public static let shortestMeeting: TimeInterval = 15 * 60

    /// Calendar events and commit sessions of `events`, minus the time `entries` cover. A meeting's project is the
    /// one its title names; commits attributed to a whole client go to the client's project their subject names,
    /// else its usual one (`ProjectCatalog`).
    public static func uncovered(
        _ events: [ActivityEvent], entries: [TimeEntry], attribution: Attribution, catalog: ProjectCatalog,
        now: Date = .now
    ) -> [Uncovered] {
        var found: [Uncovered] = []
        for meeting in events
        where meeting.kind == .meeting && meeting.duration >= shortestMeeting && meeting.end <= now {
            let title = meeting.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            for gap in uncovered(meeting.interval, by: entries, now: now) {
                found.append(
                    Uncovered(
                        source: meeting.source, key: "\(reference(meeting)):\(seconds(gap.start))", interval: gap,
                        projectId: catalog.project(named: title, client: nil), title: title, count: 1, place: nil))
            }
        }
        let commits = events.filter { $0.kind == .commit }
        let bySource = Dictionary(grouping: commits) { "\($0.source)\u{1f}\($0.hints.repository ?? "")" }
        for ofRepository in bySource.values {
            for session in sessions(from: ofRepository) {
                let first = session.commits.first!
                let last = session.commits.last!
                let project: UUID? =
                    switch attribution.target(for: first) {
                    case .project(let id): id
                    case .client(let id): catalog.project(named: first.title ?? "", client: id)
                    case nil: nil
                    }
                for gap in uncovered(session.interval, by: entries, now: now) {
                    found.append(
                        Uncovered(
                            source: first.source,
                            key:
                                "\(reference(first))…\(last.occurrence?.id ?? last.id.uuidString):\(seconds(gap.start))",
                            interval: gap, projectId: project, title: first.title ?? "",
                            count: session.commits.count, place: first.hints.repository))
                }
            }
        }
        return found.sorted { $0.interval.start < $1.interval.start }
    }

    private static func seconds(_ date: Date) -> Int { Int(date.timeIntervalSince1970) }

    /// "<scope>:<id>" of what the event observed ("cal:<event>", "git:<hash>"), so a dismissed suggestion keeps
    /// its key; the event itself when the source gave none.
    private static func reference(_ event: ActivityEvent) -> String {
        event.occurrence.map { "\($0.scope):\($0.id)" } ?? "\(event.source):\(event.id)"
    }

    /// Parts of `interval` that no session covers, at least `minimum` long.
    public static func uncovered(
        _ interval: DateInterval, by entries: [TimeEntry], minimum: TimeInterval = 15 * 60, now: Date = .now
    ) -> [DateInterval] {
        var pieces = [interval]
        for entry in entries where entry.deletedAt == nil {
            let covered = DateInterval(start: entry.startedAt, end: max(entry.startedAt, entry.endedAt ?? now))
            pieces = pieces.flatMap { piece -> [DateInterval] in
                guard let overlap = piece.intersection(with: covered), overlap.duration > 0 else { return [piece] }
                var rest: [DateInterval] = []
                if overlap.start > piece.start { rest.append(DateInterval(start: piece.start, end: overlap.start)) }
                if overlap.end < piece.end { rest.append(DateInterval(start: overlap.end, end: piece.end)) }
                return rest
            }
        }
        return pieces.filter { $0.duration >= minimum }
    }

    /// Groups commits into work sessions: commits less than `gap` apart are one session, which starts `lead`
    /// before its first commit (the work that led to it) and ends at its last.
    public static func sessions(
        from commits: [ActivityEvent], gap: TimeInterval = 90 * 60, lead: TimeInterval = 30 * 60
    ) -> [(interval: DateInterval, commits: [ActivityEvent])] {
        var groups: [[ActivityEvent]] = []
        for commit in commits.sorted(by: { $0.start < $1.start }) {
            if let last = groups.last?.last, commit.start.timeIntervalSince(last.start) <= gap {
                groups[groups.count - 1].append(commit)
            } else {
                groups.append([commit])
            }
        }
        return groups.map { group in
            (DateInterval(start: group.first!.start.addingTimeInterval(-lead), end: group.last!.start), group)
        }
    }

    /// Whether the running session deserves a question: it crossed the night (started on an earlier working
    /// day) or has run longer than both `floor` and twice the usual (median) session.
    public static func isUnusuallyLong(
        _ running: TimeEntry, history: [TimeEntry], day: WorkingDay, now: Date = .now, floor: TimeInterval = 4 * 3600
    ) -> Bool {
        guard running.isRunning else { return false }
        if day.day(of: running.startedAt) != day.day(of: now) { return true }
        let durations = history.filter { $0.endedAt != nil && $0.deletedAt == nil }.map { $0.seconds() }.sorted()
        let median = durations.isEmpty ? 0 : durations[durations.count / 2]
        return running.seconds(at: now) > max(floor, 2 * median)
    }
}

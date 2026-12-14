import BallastCore
import Foundation

/// The rules behind what waits for review: calendar events and commits no session covers, and timers that run
/// unusually long.
public enum Review {
    /// Work no session covers, before it becomes a `Suggestion` (the app words its detail).
    public struct Uncovered: Sendable, Hashable {
        public var kind: Suggestion.Kind
        public var key: String
        public var interval: DateInterval
        public var projectId: UUID?
        public var title: String
        /// How many commits or events it rests on.
        public var count: Int
        /// The repository, for commits.
        public var place: String?
    }

    /// Calendar events and commit sessions of `events`, minus the time `entries` cover. `guess` names a project
    /// from an event's title.
    public static func uncovered(
        _ events: [ActivityEvent], entries: [TimeEntry], attribution: Attribution, now: Date = .now,
        guess: (String) -> UUID?
    ) -> [Uncovered] {
        var found: [Uncovered] = []
        for meeting in events where meeting.kind == .meeting && meeting.duration >= 15 * 60 && meeting.end <= now {
            let title = meeting.title?.trimmingCharacters(in: .whitespaces) ?? ""
            for gap in uncovered(meeting.interval, by: entries, now: now) {
                found.append(
                    Uncovered(
                        kind: .calendar, key: "\(occurrence(meeting)):\(seconds(gap.start))",
                        interval: gap, projectId: guess(title), title: title, count: 1, place: nil))
            }
        }
        let commits = events.filter { $0.kind == .commit }
        for (repository, ofRepository) in Dictionary(grouping: commits, by: { $0.hints.repository ?? "" }) {
            for session in sessions(from: ofRepository) {
                let first = session.commits.first!
                let last = session.commits.last!
                for gap in uncovered(session.interval, by: entries, now: now) {
                    found.append(
                        Uncovered(
                            kind: .commits,
                            key: "git:\(hash(first))…\(hash(last)):\(seconds(gap.start))",
                            interval: gap,
                            projectId: attribution.project(for: first), title: first.title ?? "",
                            count: session.commits.count, place: repository.isEmpty ? nil : repository))
                }
            }
        }
        return found.sorted { $0.interval.start < $1.interval.start }
    }

    private static func seconds(_ date: Date) -> Int { Int(date.timeIntervalSince1970) }

    // Suggestion keys keep the shape they had before events were stored, so what was dismissed stays dismissed:
    // "cal:<event>:<gap start>" and "git:<first hash>…<last hash>:<gap start>".

    /// "cal:<event>" from a meeting's key "cal:<event>:<start>".
    private static func occurrence(_ meeting: ActivityEvent) -> String {
        guard let key = meeting.key, let colon = key.lastIndex(of: ":") else { return "cal:\(meeting.id)" }
        return String(key[..<colon])
    }

    /// The hash from a commit's key "git:<hash>".
    private static func hash(_ commit: ActivityEvent) -> String {
        commit.key.map { String($0.dropFirst("git:".count)) } ?? commit.id.uuidString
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

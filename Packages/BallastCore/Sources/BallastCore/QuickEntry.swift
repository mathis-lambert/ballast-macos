import Foundation

/// Reads a line like "1h30 review Ellie", "9-10h30 standup hybird", "yesterday 2h audit" or "ellie review" into a
/// session (with a duration or a time range) or a timer to start (without either). On device, so it works
/// offline; the project is the one whose name, or whose client's name, the line mentions.
public struct QuickEntry: Sendable, Equatable {
    public var projectId: UUID?
    public var title: String
    /// Nil: start a timer now.
    public var interval: DateInterval?

    public static func parse(
        _ text: String, projects: [Project], clients: [Client], recent: [TimeEntry] = [], now: Date = .now,
        day: WorkingDay
    ) -> QuickEntry {
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        var dayOffset = 0
        var duration: TimeInterval?
        var range: (Int, Int)?  // minutes since the working day's midnight

        words = words.filter { word in
            switch normalize(word) {
            case "yesterday", "hier":
                dayOffset = -1
                return false
            case "today", "aujourd'hui", "aujourdhui":
                return false
            default: break
            }
            if range == nil, let parsed = parseRange(word) {
                range = parsed
                return false
            }
            if duration == nil, let parsed = parseDuration(word) {
                duration = parsed
                return false
            }
            return true
        }

        let (projectId, remaining) = matchProject(
            words, projects: projects.filter { !$0.archived }, clients: clients, recent: recent)
        let title = remaining.joined(separator: " ")

        var interval: DateInterval?
        let today = day.start(of: day.day(of: now))
        let base = day.calendar.date(byAdding: .day, value: dayOffset, to: today)!
        // Day starts at 05:00; minutes are counted from that day's midnight.
        let midnight = base.addingTimeInterval(-Double(WorkingDay.startHour) * 3600)
        if let (from, to) = range {
            let start = midnight.addingTimeInterval(Double(from) * 60)
            let end = midnight.addingTimeInterval(Double(to) * 60)
            interval = DateInterval(start: start, end: end)
        } else if let duration {
            let end = dayOffset == 0 ? now : min(now, base.addingTimeInterval(13 * 3600))
            interval = DateInterval(start: end.addingTimeInterval(-duration), end: end)
        }
        return QuickEntry(projectId: projectId, title: title, interval: interval)
    }

    // MARK: Pieces

    /// "1h30", "1h", "90m", "45min", "1.5h", "1,5h", "1:30".
    static func parseDuration(_ word: String) -> TimeInterval? {
        let w = word.lowercased()
        if let m = w.wholeMatch(of: /([0-9]{1,2})h([0-9]{1,2})?(m|min)?/) {
            return Double(Int(m.1)! * 3600 + (m.2.flatMap { Int($0) } ?? 0) * 60)
        }
        if let m = w.wholeMatch(of: /([0-9]{1,3})(m|min|mn)/) { return Double(Int(m.1)! * 60) }
        if let m = w.wholeMatch(of: /([0-9]{1,2})[.,]([0-9]{1,2})h/) {
            return (Double("\(m.1).\(m.2)") ?? 0) * 3600
        }
        if let m = w.wholeMatch(of: /([0-9]{1,2}):([0-9]{2})/) { return Double(Int(m.1)! * 3600 + Int(m.2)! * 60) }
        return nil
    }

    /// "9-10:30", "9h-10h30", "14:00–15:30". Ends before starts wrap past midnight.
    static func parseRange(_ word: String) -> (Int, Int)? {
        let parts = word.lowercased().split(whereSeparator: { $0 == "-" || $0 == "–" || $0 == "—" })
        guard parts.count == 2, let from = clock(String(parts[0])), let to = clock(String(parts[1])) else { return nil }
        let fromDay = from < WorkingDay.startHour * 60 ? from + 1440 : from
        var toDay = to < WorkingDay.startHour * 60 ? to + 1440 : to
        if toDay <= fromDay { toDay += 1440 }
        return (fromDay, toDay)
    }

    static func clock(_ s: String) -> Int? {
        if let m = s.wholeMatch(of: /([0-9]{1,2})(?:[h:]([0-9]{2})?)?/) {
            let h = Int(m.1)!
            let min = m.2.flatMap { Int($0) } ?? 0
            guard h < 24, min < 60 else { return nil }
            return h * 60 + min
        }
        return nil
    }

    /// The project work on a whole client goes to, wherever that is decided (a typed client name, a folder or
    /// a rule linked to the client): its most recently tracked active project, else its first active one by name.
    public static func project(ofClient clientId: UUID, projects: [Project], recent: [TimeEntry]) -> UUID? {
        let active = projects.filter { $0.clientId == clientId && !$0.archived }
        let tracked = recent.filter { entry in entry.deletedAt == nil && active.contains { $0.id == entry.projectId } }
        return tracked.max { $0.startedAt < $1.startedAt }?.projectId
            ?? active.min { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }?.id
    }

    public static func matchProject(_ words: [String], projects: [Project], clients: [Client], recent: [TimeEntry])
        -> (UUID?, [String])
    {
        let normalized = words.map(normalize)
        // Longest names first, so "Data pipeline" beats "Data".
        for project in projects.sorted(by: { $0.name.count > $1.name.count }) {
            let name = normalize(project.name).split(separator: " ").map(String.init)
            if let at = find(name, in: normalized) {
                var rest = words
                rest.removeSubrange(at..<(at + name.count))
                return (project.id, rest)
            }
        }
        for client in clients {
            let names = [client.name].map { normalize($0).split(separator: " ").map(String.init) }
            for name in names {
                // A client's first word is enough ("hybird" for "Hybird Energy").
                let short = Array(name.prefix(1))
                for candidate in [name, short] where !candidate.isEmpty {
                    if let at = find(candidate, in: normalized) {
                        guard let id = project(ofClient: client.id, projects: projects, recent: recent) else {
                            continue
                        }
                        var rest = words
                        rest.removeSubrange(at..<(at + candidate.count))
                        return (id, rest)
                    }
                }
            }
        }
        // A word that starts a project's name ("pipe" → "Data pipeline"), at least three letters.
        for (index, word) in normalized.enumerated() where word.count >= 3 {
            let matches = projects.filter {
                normalize($0.name).split(separator: " ").contains { $0.hasPrefix(word) }
            }
            if matches.count == 1 {
                var rest = words
                rest.remove(at: index)
                return (matches[0].id, rest)
            }
        }
        return (nil, words)
    }

    static func find(_ needle: [String], in haystack: [String]) -> Int? {
        guard !needle.isEmpty, needle.count <= haystack.count else { return nil }
        for start in 0...(haystack.count - needle.count) where Array(haystack[start..<(start + needle.count)]) == needle
        {
            return start
        }
        return nil
    }

    static func normalize(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .punctuationCharacters)
    }
}

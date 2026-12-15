import ActivityKit
import Foundation

/// A stretch of an agent working: from the request that set it going (or its first step) to its last step
/// before a pause of more than `AgentSession.Rules.gap` or the next request.
struct Stretch: Codable, Sendable, Equatable {
    var start: Date
    var end: Date
    var steps: Int
    /// Names of the files it wrote, in the order it first wrote them, a dozen at most.
    var files: [String] = []
    /// Files written beyond those.
    var moreFiles = 0

    static let fileLimit = 12

    mutating func wrote(_ paths: [String]) {
        for name in paths.map({ URL(fileURLWithPath: $0).lastPathComponent }) where !files.contains(name) {
            if files.count < Self.fileLimit { files.append(name) } else { moreFiles += 1 }
        }
    }
}

/// What reading a session's new lines found: stretches that grew or ended, and when you acted.
struct SessionReading: Sendable, Equatable {
    var stretches: [Stretch] = []
    var yours: [Date] = []

    var isEmpty: Bool { stretches.isEmpty && yours.isEmpty }
}

/// One session log as read so far, kept between reads (and launches) so that only new lines are read: where
/// reading stopped, the session's working directory and first request, and the stretch still growing.
struct AgentSession: Codable, Sendable, Equatable {
    struct Rules: Sendable {
        /// Steps further apart are two stretches: the agent stopped (or waited on something long).
        var gap: TimeInterval = 5 * 60
        /// Nothing before this is counted (the first read's look back, or when the user last cleared).
        var notBefore: Date = .distantPast
        /// When tracking was paused: nothing then is counted.
        var pauses: [DateInterval] = []

        func counts(_ date: Date) -> Bool { date >= notBefore && !pauses.contains { $0.contains(date) } }
    }

    var tool: AgentTool
    /// Unique among sessions: the tool and the log's name.
    var key: String
    /// Bytes of the log read so far (whole lines only).
    var offset: UInt64 = 0
    var cwd: String?
    /// A subagent's log: its requests come from another agent.
    var isSidechain = false
    /// The first request you made, cleaned and cut short.
    var request: String?
    var open: Stretch?
    /// Whether `open` changed since it was last reported.
    var changed = false
    /// When the latest request came, until the agent's first step: the stretch it sets going starts there.
    var turnStart: Date?
    /// The agent asked for an approval: its next step is when you gave it.
    var awaitsApproval = false
    var lastActivity: Date?

    init(tool: AgentTool, key: String, isSidechain: Bool = false) {
        self.tool = tool
        self.key = key
        self.isSidechain = isSidechain
    }

    /// Takes one line in, in the order of the log.
    mutating func take(_ line: AgentLine, rules: Rules, into reading: inout SessionReading) {
        if cwd == nil, let directory = line.cwd, !directory.isEmpty { cwd = directory }
        if line.isSidechain { isSidechain = true }
        let yours = line.byYou && !isSidechain
        if yours, request == nil, let asked = line.request { request = asked }
        guard let at = line.at else { return }
        guard rules.counts(at) else {
            // Paused or before what is read: a stretch never spans it.
            close(into: &reading)
            turnStart = nil
            return
        }
        lastActivity = max(lastActivity ?? at, at)
        if line.startsTurn {
            // The agent was waiting: what it did before is over.
            close(into: &reading)
            turnStart = at
            if yours { reading.yours.append(at) }
        }
        guard line.isStep else { return }
        if (awaitsApproval && !isSidechain) || (yours && !line.startsTurn) { reading.yours.append(at) }
        awaitsApproval = line.asksApproval
        if var stretch = open, at.timeIntervalSince(stretch.end) <= rules.gap {
            stretch.end = max(stretch.end, at)
            stretch.steps += 1
            stretch.wrote(line.files)
            open = stretch
        } else {
            close(into: &reading)
            // From the request that set it going, when the agent answered it without a long wait.
            let start = turnStart.flatMap { $0 <= at && at.timeIntervalSince($0) <= rules.gap ? $0 : nil } ?? at
            var stretch = Stretch(start: start, end: at, steps: 1)
            stretch.wrote(line.files)
            open = stretch
        }
        turnStart = nil
        changed = true
    }

    /// Reports the stretch still growing, if it changed: called once the new lines are read.
    mutating func flush(into reading: inout SessionReading) {
        if changed, let open { reading.stretches.append(open) }
        changed = false
    }

    private mutating func close(into reading: inout SessionReading) {
        flush(into: &reading)
        open = nil
    }

    // MARK: Events

    /// A stretch's description, kept with its event and given to the model that writes descriptions:
    /// "“Fix the login redirect” · 14 steps · edited LoginView.swift, AuthStore.swift +2". English, like the
    /// rest of what the model reads.
    func title(of stretch: Stretch) -> String {
        var parts: [String] = []
        if isSidechain {
            parts.append("subagent")
        } else if let request {
            parts.append("“\(request)”")
        }
        parts.append(stretch.steps == 1 ? "1 step" : "\(stretch.steps) steps")
        if !stretch.files.isEmpty {
            let more = stretch.files.count - 4 + stretch.moreFiles
            let names = stretch.files.prefix(4).joined(separator: ", ")
            parts.append("edited \(names)" + (more > 0 ? " +\(more)" : ""))
        }
        return parts.joined(separator: " · ")
    }

    /// You around a request or an approval: composing it before, watching the agent start after.
    static let yourWindow = (before: TimeInterval(2 * 60), after: TimeInterval(60))

    /// The events a reading gives: one per stretch (the same key while it grows) and one per time you acted.
    func events(_ reading: SessionReading, source: SourceID, hints: Hints = Hints()) -> [ActivityEvent] {
        guard let cwd else { return [] }
        let stretches = reading.stretches.map { stretch in
            ActivityEvent(
                source: source, kind: .agent, start: stretch.start, end: stretch.end, appName: tool.name,
                title: title(of: stretch), path: cwd, hints: hints,
                key: "agent:\(key):\(Int(stretch.start.timeIntervalSince1970))")
        }
        let yours = Set(reading.yours.map { Int($0.timeIntervalSince1970) }).sorted().map { second in
            let at = Date(timeIntervalSince1970: TimeInterval(second))
            return ActivityEvent(
                source: source, kind: .prompt, start: at.addingTimeInterval(-Self.yourWindow.before),
                end: at.addingTimeInterval(Self.yourWindow.after), appName: tool.name, path: cwd, hints: hints,
                key: "agent-you:\(key):\(second)")
        }
        return stretches + yours
    }
}

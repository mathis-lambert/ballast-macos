import ActivityKit
import Foundation

/// What the source remembers between reads and launches: each session log read so far, and when the user
/// last cleared what was recorded (nothing earlier is read again).
struct AgentLogState: Codable, Sendable, Equatable {
    var notBefore: Date = .distantPast
    /// By the log's path.
    var sessions: [String: AgentSession] = [:]
}

/// Finds the session logs that changed in the work folders and reads their new lines, off the main actor.
/// Pure but for reading files: the roots are given, so tests read fixtures.
struct AgentLogScanner: Sendable {
    var claudeRoot: URL
    var codexRoot: URL
    /// How far back a log never read before is read.
    var lookback: TimeInterval = ActivityEngine.lookback
    var gap: TimeInterval = 5 * 60

    static let standard = AgentLogScanner(
        claudeRoot: FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude/projects"),
        codexRoot: FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex/sessions"))

    struct Scan: Sendable {
        var state: AgentLogState
        /// Logs whose session works outside the work folders, left alone until the folders change.
        var ignored: Set<String>
        /// Events without hints (the caller adds the repository's), by working directory.
        var events: [ActivityEvent]
        /// Lines read, for the observed log.
        var lines = 0
    }

    /// Reads what is new in every log modified since the look back, in sessions whose working directory is in
    /// a work folder.
    func scan(_ state: AgentLogState, ignored: Set<String>, context: SourceContext, source: SourceID, now: Date)
        -> Scan
    {
        let folders = context.folders.innermostFirst
        let oldest = max(state.notBefore, now.addingTimeInterval(-lookback))
        let rules = AgentSession.Rules(gap: gap, notBefore: oldest, pauses: context.pauses)
        var result = Scan(state: state, ignored: ignored, events: [])
        var seen = Set<String>()
        for (tool, url, size) in logs(folders: folders, since: oldest) {
            let path = url.path
            seen.insert(path)
            guard !result.ignored.contains(path) else { continue }
            var session =
                result.state.sessions[path]
                ?? AgentSession(
                    tool: tool, key: "\(tool.rawValue):\(url.deletingPathExtension().lastPathComponent)",
                    isSidechain: path.contains("/subagents/"))
            // Rewritten from the start: read it again.
            if size < session.offset { session = AgentSession(tool: tool, key: session.key) }
            guard size > session.offset else { continue }
            var reading = SessionReading()
            var outside = false
            session.offset = LogFile.lines(of: url, from: session.offset) { line in
                result.lines += 1
                guard let parsed = tool.parse(line) else { return true }
                session.take(parsed, rules: rules, into: &reading)
                if let cwd = session.cwd, folders.place(of: cwd) == nil {
                    outside = true
                    return false
                }
                return true
            }
            if outside {
                result.ignored.insert(path)
                result.state.sessions[path] = nil
                continue
            }
            session.flush(into: &reading)
            result.events += session.events(reading, source: source)
            result.state.sessions[path] = session
        }
        // Logs no longer modified within the look back (or gone) are forgotten: read again if they change.
        result.state.sessions = result.state.sessions.filter { seen.contains($0.key) }
        return result
    }

    /// The logs modified since `oldest`: Claude Code's only in folders named after a work folder (its folders
    /// encode the working directory), Codex's all (its are by date; the working directory is on the first line).
    func logs(folders: [WorkFolder], since oldest: Date) -> [(AgentTool, URL, UInt64)] {
        guard !folders.isEmpty else { return [] }
        let manager = FileManager.default
        let prefixes = folders.map { Self.encoded($0.path) }
        let projects = ((try? manager.contentsOfDirectory(atPath: claudeRoot.path)) ?? []).filter { name in
            // Long paths are cut and hashed: those are checked by their working directory.
            prefixes.contains { name.hasPrefix($0) } || name.count > 180
        }
        return projects.flatMap { files(in: claudeRoot.appending(path: $0), tool: .claudeCode, since: oldest) }
            + files(in: codexRoot, tool: .codex, since: oldest)
    }

    private func files(in root: URL, tool: AgentTool, since oldest: Date) -> [(AgentTool, URL, UInt64)] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard
            let enumerator = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        else { return [] }
        var found: [(AgentTool, URL, UInt64)] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                let modified = values.contentModificationDate, modified >= oldest
            else { continue }
            found.append((tool, url.standardizedFileURL, UInt64(values.fileSize ?? 0)))
        }
        return found.sorted { $0.1.path < $1.1.path }
    }

    /// How Claude Code names a working directory's folder: every character but ASCII letters and digits
    /// becomes "-" ("/Users/me/Code/hybird" → "-Users-me-Code-hybird").
    static func encoded(_ path: String) -> String {
        String(path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }
}

/// Reads a log's complete lines from an offset, a few megabytes at a time; a last line still being written is
/// left for the next read.
enum LogFile {
    static let chunk = 4 << 20

    /// Calls `line` for each complete line from `offset` (`false` stops); returns the offset after the last line
    /// handed over.
    static func lines(of url: URL, from offset: UInt64, _ line: (Data) -> Bool) -> UInt64 {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return offset }
        defer { try? handle.close() }
        do { try handle.seek(toOffset: offset) } catch { return offset }
        var position = offset
        var buffer = Data()
        while let data = try? handle.read(upToCount: chunk), !data.isEmpty {
            buffer.append(data)
            var start = buffer.startIndex
            while let newline = buffer[start...].firstIndex(of: 0x0A) {
                let content = buffer[start..<newline]
                position += UInt64(newline - start + 1)
                start = buffer.index(after: newline)
                if !content.isEmpty, !line(Data(content)) { return position }
            }
            buffer = Data(buffer[start...])
        }
        return position
    }
}

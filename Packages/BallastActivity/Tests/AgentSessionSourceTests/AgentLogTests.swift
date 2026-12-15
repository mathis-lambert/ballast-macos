import ActivityKit
import Foundation
import Testing

@testable import AgentSessionSource

let base = LogDate.parse("2026-12-14T09:00:00.000Z")!
func at(_ minutes: Double) -> Date { base.addingTimeInterval(minutes * 60) }
func stamp(_ minutes: Double) -> String { at(minutes).formatted(LogDate.fractional) }
let project = "/Users/me/Code/hybird"

/// Claude Code lines shaped like the real ones (fields trimmed to what matters, plus some that don't).
enum Claude {
    static func prompt(_ minutes: Double, _ text: String, origin: String? = "human", sidechain: Bool = false) -> String
    {
        let origin = origin.map { #","origin":{"kind":"\#($0)"}"# } ?? ""
        return
            #"{"parentUuid":null,"isSidechain":\#(sidechain),"type":"user","message":{"role":"user","content":\#(json(text))},"uuid":"u","timestamp":"\#(stamp(minutes))","cwd":"\#(project)","sessionId":"s1","version":"2.1.0","gitBranch":"main"\#(origin)}"#
    }

    static func toolUse(_ minutes: Double, tool: String = "Bash", file: String? = nil, stop: String = "tool_use")
        -> String
    {
        let input = file.map { #"{"file_path":"\#($0)","content":"let secret = 1\n"}"# } ?? #"{"command":"ls"}"#
        return
            #"{"type":"assistant","message":{"model":"m","role":"assistant","stop_reason":"\#(stop)","content":[{"type":"tool_use","id":"t1","name":"\#(tool)","input":\#(input)}]},"timestamp":"\#(stamp(minutes))","cwd":"\#(project)","sessionId":"s1"}"#
    }

    static func toolResult(_ minutes: Double, decision: String = "config") -> String {
        #"{"type":"user","message":{"role":"user","content":[{"tool_use_id":"t1","type":"tool_result","content":"total 0"}]},"permissionDecision":{"decision":"accept","source":"\#(decision)"},"toolUseResult":{"stdout":"total 0"},"timestamp":"\#(stamp(minutes))","cwd":"\#(project)","sessionId":"s1"}"#
    }

    static func reply(_ minutes: Double) -> String {
        #"{"type":"assistant","message":{"role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"Done."}]},"timestamp":"\#(stamp(minutes))","cwd":"\#(project)","sessionId":"s1"}"#
    }

    static func json(_ text: String) -> String {
        String(decoding: try! JSONEncoder().encode(text), as: UTF8.self)
    }
}

/// Codex rollout lines shaped like the real ones.
enum Codex {
    static func meta(_ minutes: Double, subagent: Bool = false) -> String {
        let source = subagent ? #"{"subagent":{"other":"guardian"}}"# : #""vscode""#
        return
            #"{"timestamp":"\#(stamp(minutes))","type":"session_meta","payload":{"id":"c1","timestamp":"\#(stamp(minutes))","cwd":"\#(project)","originator":"Codex Desktop","cli_version":"0.1","source":\#(source)}}"#
    }

    static func user(_ minutes: Double, _ text: String, provenance: String? = "user") -> String {
        let metadata =
            provenance.map {
                #","internal_chat_message_metadata_passthrough":{"content_item_metadata":[{"provenance":{"type":"\#($0)"}}]}"#
            } ?? ""
        return
            #"{"timestamp":"\#(stamp(minutes))","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":\#(Claude.json(text))}]\#(metadata)}}"#
    }

    static func call(_ minutes: Double) -> String {
        #"{"timestamp":"\#(stamp(minutes))","type":"response_item","payload":{"type":"function_call","name":"exec_command","arguments":"{\"cmd\":\"ls\"}","call_id":"c"}}"#
    }

    static func patch(_ minutes: Double, _ path: String) -> String {
        #"{"timestamp":"\#(stamp(minutes))","type":"response_item","payload":{"type":"custom_tool_call","name":"apply_patch","call_id":"p","input":"*** Begin Patch\n*** Update File: \#(path)\n@@\n-old\n+new\n*** End Patch"}}"#
    }

    static func event(_ minutes: Double, _ type: String) -> String {
        #"{"timestamp":"\#(stamp(minutes))","type":"event_msg","payload":{"type":"\#(type)"}}"#
    }
}

func parse(_ tool: AgentTool, _ line: String) -> AgentLine? { tool.parse(Data(line.utf8)) }

/// Runs lines through a session as the scanner does.
func read(_ tool: AgentTool, _ lines: [String], rules: AgentSession.Rules = .init(), sidechain: Bool = false)
    -> (AgentSession, SessionReading)
{
    var session = AgentSession(tool: tool, key: "\(tool.rawValue):test", isSidechain: sidechain)
    var reading = SessionReading()
    for line in lines {
        if let parsed = parse(tool, line) { session.take(parsed, rules: rules, into: &reading) }
    }
    session.flush(into: &reading)
    return (session, reading)
}

@Suite struct ClaudeCodeParsingTests {
    @Test func aPromptIsYoursAndGivesTheRequestWithoutInjectedContext() throws {
        let line = try #require(
            parse(
                .claudeCode,
                Claude.prompt(
                    0, "<system-reminder>Today is Monday.</system-reminder>\n  Fix the   login redirect\nplease")))
        #expect(line.startsTurn && line.byYou && !line.isStep)
        #expect(line.request == "Fix the login redirect please")
        #expect(line.cwd == project)
        #expect(line.at == at(0))
    }

    @Test func notificationsMetaAndSubagentRequestsAreNotYours() throws {
        #expect(
            parse(.claudeCode, Claude.prompt(0, "<task-notification> done", origin: "task-notification"))?.byYou
                == false)
        #expect(parse(.claudeCode, Claude.prompt(0, "Explore the repo", origin: nil, sidechain: true))?.byYou == false)
        #expect(parse(.claudeCode, Claude.prompt(0, "This session is being continued from…"))?.byYou == false)
        // Older logs have no origin: the text decides.
        #expect(parse(.claudeCode, Claude.prompt(0, "Add a test", origin: nil))?.byYou == true)
        #expect(
            parse(.claudeCode, Claude.prompt(0, "<local-command-stdout>ok</local-command-stdout>", origin: nil))?.byYou
                == false)
        // A slash command is you, but no request to describe.
        let command = parse(.claudeCode, Claude.prompt(0, "<command-name>/compact</command-name>"))
        #expect(command?.byYou == true && command?.request == nil)
    }

    @Test func toolUseNamesTheFilesWrittenNeverTheirContent() throws {
        let write = try #require(
            parse(.claudeCode, Claude.toolUse(1, tool: "Write", file: "/Users/me/Code/hybird/a.swift")))
        #expect(write.isStep && write.files == ["/Users/me/Code/hybird/a.swift"])
        #expect(parse(.claudeCode, Claude.toolUse(1, tool: "Read", file: "/x/b.swift"))?.files == [])
    }

    @Test func aToolResultIsAStepAndYourApprovalWhenYouGaveIt() throws {
        let auto = try #require(parse(.claudeCode, Claude.toolResult(2)))
        #expect(auto.isStep && !auto.byYou && !auto.startsTurn)
        #expect(parse(.claudeCode, Claude.toolResult(2, decision: "user_temporary"))?.byYou == true)
    }

    @Test func malformedAndUnknownLinesAreSkipped() {
        #expect(parse(.claudeCode, #"{"type":"assistant","timestamp":"#) == nil)
        #expect(parse(.claudeCode, "not json at all") == nil)
        #expect(parse(.claudeCode, #"{"type":"custom-title","customTitle":"x","sessionId":"s"}"#) == nil)
        #expect(parse(.claudeCode, #"{"type":"file-history-snapshot","snapshot":{"user":1}}"#) == nil)
        // A field of an unexpected shape drops alone.
        let odd = parse(.claudeCode, #"{"type":"assistant","timestamp":"\#(stamp(0))","cwd":42,"message":"?"}"#)
        #expect(odd?.isStep == true && odd?.cwd == nil && odd?.at == at(0))
    }
}

@Suite struct CodexParsingTests {
    @Test func metaGivesTheDirectoryAndWhetherASubagentRuns() throws {
        #expect(parse(.codex, Codex.meta(0))?.cwd == project)
        #expect(parse(.codex, Codex.meta(0))?.isSidechain == false)
        #expect(parse(.codex, Codex.meta(0, subagent: true))?.isSidechain == true)
    }

    @Test func onlyWhatTheUserTypedIsARequest() throws {
        let asked = try #require(parse(.codex, Codex.user(1, "Rename the store")))
        #expect(asked.startsTurn && asked.byYou && asked.request == "Rename the store")
        let context = try #require(
            parse(.codex, Codex.user(1, "<environment_context>cwd</environment_context>", provenance: nil)))
        #expect(context.startsTurn && !context.byYou)
        #expect(
            parse(.codex, Codex.user(1, "# AGENTS.md instructions for /x", provenance: "agents_md"))?.byYou == false)
        let ide = parse(
            .codex,
            Codex.user(
                1, "# Context from my IDE setup:\n## Open tabs\n## My request for Codex:\nAdd paging", provenance: nil))
        #expect(ide?.byYou == true && ide?.request == "Add paging")
    }

    @Test func callsPatchesAndEventsAreSteps() throws {
        #expect(parse(.codex, Codex.call(2))?.isStep == true)
        #expect(
            parse(.codex, Codex.patch(2, "/Users/me/Code/hybird/Store.swift"))?.files == [
                "/Users/me/Code/hybird/Store.swift"
            ])
        #expect(parse(.codex, Codex.event(2, "task_complete"))?.isStep == true)
        #expect(parse(.codex, Codex.event(2, "task_started"))?.startsTurn == true)
        #expect(parse(.codex, Codex.event(2, "exec_approval_request"))?.asksApproval == true)
        #expect(parse(.codex, Codex.event(2, "token_count")) == nil)
        let message =
            #"{"timestamp":"\#(stamp(3))","type":"event_msg","payload":{"type":"user_message","message":"Ship it"}}"#
        #expect(parse(.codex, message)?.request == "Ship it")
    }

    @Test func legacyLinesWithoutTimesAndBrokenLinesGiveNothingToCount() {
        #expect(parse(.codex, #"{"id":"x","timestamp":"2025-09-01T10:00:00Z","instructions":"…"}"#) == nil)
        #expect(parse(.codex, #"{"record_type":"state"}"#) == nil)
        #expect(parse(.codex, #"{"type":"function_call","name":"shell","arguments":"{}"}"#) == nil)
        #expect(parse(.codex, #"{"timestamp":"\#(stamp(0))","type":"response_item","payload":"#) == nil)
    }
}

@Suite struct AgentSessionTests {
    @Test func stepsCloseTogetherAreOneStretchFromTheRequest() {
        let (session, reading) = read(
            .claudeCode,
            [
                Claude.prompt(0, "Fix the login redirect"), Claude.toolUse(0.5), Claude.toolResult(1),
                Claude.toolUse(3, tool: "Edit", file: "/Users/me/Code/hybird/LoginView.swift"), Claude.reply(4),
            ])
        #expect(reading.stretches == [Stretch(start: at(0), end: at(4), steps: 4, files: ["LoginView.swift"])])
        #expect(reading.yours == [at(0)])
        #expect(
            session.title(of: reading.stretches[0]) == "“Fix the login redirect” · 4 steps · edited LoginView.swift")
    }

    @Test func aGapOverFiveMinutesSplitsAStretch() {
        let (_, reading) = read(
            .claudeCode,
            [Claude.prompt(0, "Run the suite"), Claude.toolUse(1), Claude.toolResult(12), Claude.reply(13)])
        #expect(reading.stretches.map(\.start) == [at(0), at(12)])
        #expect(reading.stretches.map(\.end) == [at(1), at(13)])
    }

    @Test func aNewRequestEndsTheStretchEvenAfterAShortWait() {
        let (_, reading) = read(
            .claudeCode,
            [
                Claude.prompt(0, "First"), Claude.reply(1), Claude.prompt(3, "Second"), Claude.toolUse(3.2),
                Claude.reply(4),
            ])
        // The agent waited 1–3 for you: not its time.
        #expect(
            reading.stretches.map { DateInterval(start: $0.start, end: $0.end) } == [
                DateInterval(start: at(0), end: at(1)), DateInterval(start: at(3), end: at(4)),
            ])
        #expect(reading.yours == [at(0), at(3)])
    }

    @Test func approvalsAreYoursInBothTools() {
        let claude = read(.claudeCode, [Claude.toolUse(0), Claude.toolResult(1, decision: "user_temporary")]).1
        #expect(claude.yours == [at(1)])
        let codex = read(
            .codex, [Codex.meta(0), Codex.call(1), Codex.event(1.5, "exec_approval_request"), Codex.call(4)]
        ).1
        #expect(codex.yours == [at(4)])
    }

    @Test func aSubagentsRequestsAreNeverYours() {
        let (session, reading) = read(
            .codex, [Codex.meta(0, subagent: true), Codex.user(0.1, "Review this"), Codex.call(1)])
        #expect(reading.yours.isEmpty && session.request == nil)
        #expect(session.title(of: reading.stretches[0]) == "subagent · 1 step")
    }

    @Test func pausesAndWhatCameBeforeAreNotCounted() {
        var rules = AgentSession.Rules()
        rules.notBefore = at(1)
        rules.pauses = [DateInterval(start: at(4), end: at(6))]
        let (session, reading) = read(
            .claudeCode,
            [
                Claude.prompt(0, "Old request"), Claude.toolUse(0.5), Claude.toolUse(2), Claude.toolUse(3),
                Claude.toolUse(5), Claude.toolUse(7), Claude.toolUse(8),
            ], rules: rules)
        #expect(reading.stretches.map { [$0.start, $0.end] } == [[at(2), at(3)], [at(7), at(8)]])
        #expect(reading.yours.isEmpty)
        // The request still names the session.
        #expect(session.request == "Old request")
    }

    @Test func readingInPiecesGivesTheSameStretchAsAtOnce() {
        let lines = [Claude.prompt(0, "Go"), Claude.toolUse(1), Claude.toolUse(2), Claude.toolUse(3)]
        var session = AgentSession(tool: .claudeCode, key: "k")
        var first = SessionReading()
        for line in lines.prefix(2) { session.take(parse(.claudeCode, line)!, rules: .init(), into: &first) }
        session.flush(into: &first)
        // Kept between reads (and launches).
        session = try! JSONDecoder().decode(AgentSession.self, from: JSONEncoder().encode(session))
        var second = SessionReading()
        for line in lines.dropFirst(2) { session.take(parse(.claudeCode, line)!, rules: .init(), into: &second) }
        session.flush(into: &second)
        #expect(first.stretches.map(\.start) == [at(0)])
        #expect(second.stretches == [Stretch(start: at(0), end: at(3), steps: 3)])
        // Same key: the stored event grows instead of doubling.
        let events = (session.events(first, source: .agentSessions) + session.events(second, source: .agentSessions))
            .filter { $0.kind == .agent }
        #expect(Set(events.map(\.key)).count == 1)
    }

    @Test func eventsCarryTheDirectoryAndWindowsAroundYourActions() {
        let (session, reading) = read(.claudeCode, [Claude.prompt(10, "Go"), Claude.toolUse(11)])
        let events = session.events(reading, source: .agentSessions)
        let agent = events.first { $0.kind == .agent }
        let you = events.first { $0.kind == .prompt }
        #expect(agent?.path == project && agent?.appName == "Claude Code")
        #expect(you?.interval == DateInterval(start: at(8), end: at(11)))
        #expect(you?.title == nil)
    }

    @Test func manyFilesAreNamedAFewAndCounted() {
        let edits = (1...7).map { Claude.toolUse(Double($0) / 10, tool: "Write", file: "/p/f\($0).swift") }
        let (session, reading) = read(.claudeCode, [Claude.prompt(0, "Split")] + edits)
        #expect(session.title(of: reading.stretches[0]).hasSuffix("edited f1.swift, f2.swift, f3.swift, f4.swift +3"))
    }
}

@Suite struct AgentLogScannerTests {
    func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "agent-logs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func write(_ lines: [String], to url: URL, append: Bool = false, partial: String? = nil) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = lines.map { $0 + "\n" }.joined() + (partial ?? "")
        if append, let handle = try? FileHandle(forWritingTo: url) {
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
            try handle.close()
        } else {
            try Data(text.utf8).write(to: url)
        }
    }

    @Test func readsOnlyNewCompleteLinesAndOnlyInWorkFolders() throws {
        let root = try folder()
        let scanner = AgentLogScanner(
            claudeRoot: root.appending(path: "claude"), codexRoot: root.appending(path: "codex"))
        let context = SourceContext(folders: [WorkFolder(path: project)])
        let log = scanner.claudeRoot.appending(path: AgentLogScanner.encoded(project) + "/s1.jsonl")
        let elsewhere = scanner.claudeRoot.appending(path: "-Users-me-Downloads/s2.jsonl")
        let codex = scanner.codexRoot.appending(path: "2026/12/14/rollout-x.jsonl")
        try write([Claude.prompt(0, "Go"), Claude.toolUse(1), "{broken"], to: log, partial: #"{"type":"assist"#)
        try write(
            [Claude.prompt(0, "Elsewhere").replacingOccurrences(of: project, with: "/Users/me/Downloads")],
            to: elsewhere)
        try write(
            [Codex.meta(0).replacingOccurrences(of: project, with: "/tmp/other"), Codex.call(1)], to: codex)
        let now = at(30)

        let first = scanner.scan(AgentLogState(), ignored: [], context: context, source: .agentSessions, now: now)
        #expect(first.state.sessions.keys.map { URL(fileURLWithPath: $0).lastPathComponent } == ["s1.jsonl"])
        #expect(first.ignored.count == 1)  // Codex outside the folders
        #expect(first.events.filter { $0.kind == .agent }.map(\.end) == [at(1)])
        // The half-written line waits: the offset stops before it.
        let offset = try #require(first.state.sessions.values.first?.offset)
        #expect(offset == UInt64(try Data(contentsOf: log).count - #"{"type":"assist"#.utf8.count))

        // The line is finished, and more come.
        let rest = #"ant","message":{"content":[]},"timestamp":"\#(stamp(2))","cwd":"\#(project)"}"#
        try write([rest, Claude.toolUse(3)], to: log, append: true)
        let second = scanner.scan(
            first.state, ignored: first.ignored, context: context, source: .agentSessions, now: now)
        #expect(second.events.filter { $0.kind == .agent }.map { [$0.start, $0.end] } == [[at(0), at(3)]])
        #expect(second.events.filter { $0.kind == .prompt }.isEmpty)  // the request was reported already

        // Nothing new: nothing read.
        let third = scanner.scan(
            second.state, ignored: second.ignored, context: context, source: .agentSessions, now: now)
        #expect(third.events.isEmpty && third.lines == 0)
    }

    @Test func aClearedStateReadsNothingEarlier() throws {
        let root = try folder()
        let scanner = AgentLogScanner(
            claudeRoot: root.appending(path: "claude"), codexRoot: root.appending(path: "codex"))
        let log = scanner.codexRoot.appending(path: "2026/12/14/rollout-y.jsonl")
        try write([Codex.meta(0), Codex.user(0, "Go"), Codex.call(1), Codex.call(20)], to: log)
        let scan = scanner.scan(
            AgentLogState(notBefore: at(10)), ignored: [], context: SourceContext(folders: [WorkFolder(path: project)]),
            source: .agentSessions, now: at(30))
        #expect(scan.events.map(\.kind) == [.agent])
        #expect(scan.events.first?.start == at(20))
    }

    @Test func claudeEncodesWorkingDirectories() {
        #expect(
            AgentLogScanner.encoded("/Users/mathis.lambert/Documents/_WORK/projects.nosync")
                == "-Users-mathis-lambert-Documents--WORK-projects-nosync")
    }
}

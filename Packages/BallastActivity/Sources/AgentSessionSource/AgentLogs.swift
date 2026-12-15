import Foundation

/// A coding agent whose local session logs are read.
public enum AgentTool: String, Codable, Sendable, CaseIterable {
    /// `~/.claude/projects/<encoded working directory>/<session>.jsonl`, subagents in `<session>/subagents/`.
    case claudeCode
    /// `~/.codex/sessions/YYYY/MM/DD/rollout-….jsonl`.
    case codex

    /// Its name, as people call it (not translated).
    public var name: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        }
    }

    func parse(_ line: Data) -> AgentLine? {
        switch self {
        case .claudeCode: ClaudeCodeLog.parse(line)
        case .codex: CodexLog.parse(line)
        }
    }
}

/// What one line of a session log says, reduced to what the tracker needs: when, where, who acted. Never the
/// code, a diff, a tool's output or the conversation, only the request's first words and the names of files.
struct AgentLine: Sendable, Equatable {
    var at: Date?
    /// The session's working directory.
    var cwd: String?
    /// The agent did something: a reply, a tool call, a tool's result.
    var isStep = false
    /// A new request reached the agent (from you, a scheduled task or another agent): its previous work is over.
    var startsTurn = false
    /// You acted: a request or an approval.
    var byYou = false
    /// What you asked, cleaned of injected context and cut short; nil for approvals and commands.
    var request: String?
    /// Files the agent wrote (full paths; only names are kept).
    var files: [String] = []
    /// The agent waits for your approval: its next step is when you gave it.
    var asksApproval = false
    /// The session works for another agent (a subagent): its requests are not yours.
    var isSidechain = false
}

// MARK: - Claude Code

/// Claude Code's transcript lines: `{ type: "user" | "assistant" | …, timestamp, cwd, isSidechain, isMeta,
/// origin: { kind }, message: { content: string | [block] }, permissionDecision: { source } }`. Other line types
/// (summaries, titles, snapshots, request logs) say nothing about time spent and are skipped.
enum ClaudeCodeLog {
    /// Tools that write files, and the input naming the file.
    static let writers: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]

    static func parse(_ data: Data) -> AgentLine? {
        // Most of a transcript's bytes are lines no step is in: only decode those that may be one.
        guard data.contains(#""user""#) || data.contains(#""assistant""#),
            let entry = try? JSONDecoder().decode(Entry.self, from: data)
        else { return nil }
        var line = AgentLine(at: entry.timestamp.flatMap(LogDate.parse), cwd: entry.cwd)
        line.isSidechain = entry.isSidechain ?? false
        switch entry.type {
        case "assistant":
            line.isStep = true
            for block in entry.message?.content?.blocks ?? [] where block.type == "tool_use" {
                if let name = block.name, writers.contains(name),
                    let path = block.input?.filePath ?? block.input?.notebookPath
                {
                    line.files.append(path)
                }
            }
        case "user":
            let content = entry.message?.content
            if content?.blocks.contains(where: { $0.type == "tool_result" }) == true {
                // A tool's result: the agent at work. Approved by you when the decision came from you.
                line.isStep = true
                line.byYou = !line.isSidechain && entry.permissionDecision?.source?.hasPrefix("user") == true
            } else {
                line.startsTurn = true
                let text = content?.texts.first ?? ""
                line.byYou = isYours(entry, text: text)
                if line.byYou { line.request = content?.texts.lazy.compactMap(Request.clean).first }
            }
        default:
            return nil
        }
        return line
    }

    /// Whether a request is the user's: not a subagent's, not injected by the app (a reminder, a skill, a
    /// summary of a compacted session, a notification that a background task ended).
    static func isYours(_ entry: Entry, text: String) -> Bool {
        if entry.isSidechain == true || entry.isMeta == true { return false }
        let text = Request.strippingReminders(text).trimmingCharacters(in: .whitespacesAndNewlines)
        let injected = [
            "<task-notification", "<local-command", "<artifact-content", "This session is being continued",
            "Caveat:",
        ]
        if injected.contains(where: text.hasPrefix) { return false }
        if let kind = entry.origin?.kind { return kind == "human" }
        if let origin = entry.turnOrigin { return origin == "human" }
        return !text.isEmpty
    }

    struct Entry: Decodable {
        var type: String?
        var timestamp: String?
        var cwd: String?
        var isSidechain: Bool?
        var isMeta: Bool?
        var origin: Origin?
        var turnOrigin: String?
        var message: Message?
        var permissionDecision: Decision?

        struct Origin: Decodable { var kind: String? }
        struct Decision: Decodable { var source: String? }
        struct Message: Decodable { var content: Content? }

        enum CodingKeys: String, CodingKey {
            case type, timestamp, cwd, isSidechain, isMeta, origin, turnOrigin, message, permissionDecision
        }

        // Field by field: a field of an unexpected shape is dropped alone, not the line.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            type = c.lenient(String.self, .type)
            timestamp = c.lenient(String.self, .timestamp)
            cwd = c.lenient(String.self, .cwd)
            isSidechain = c.lenient(Bool.self, .isSidechain)
            isMeta = c.lenient(Bool.self, .isMeta)
            origin = c.lenient(Origin.self, .origin)
            turnOrigin = c.lenient(String.self, .turnOrigin)
            message = c.lenient(Message.self, .message)
            permissionDecision = c.lenient(Decision.self, .permissionDecision)
        }
    }

    /// A message's content: a string, or blocks (text, tool use, tool result, image…).
    struct Content: Decodable {
        var blocks: [Block] = []
        var texts: [String] = []

        struct Block: Decodable {
            var type: String?
            var text: String?
            var name: String?
            var input: Input?

            enum CodingKeys: String, CodingKey { case type, text, name, input }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                type = c.lenient(String.self, .type)
                text = c.lenient(String.self, .text)
                name = c.lenient(String.self, .name)
                input = c.lenient(Input.self, .input)
            }
        }

        struct Input: Decodable {
            var filePath: String?
            var notebookPath: String?
            enum CodingKeys: String, CodingKey {
                case filePath = "file_path"
                case notebookPath = "notebook_path"
            }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                filePath = c.lenient(String.self, .filePath)
                notebookPath = c.lenient(String.self, .notebookPath)
            }
        }

        init(from decoder: Decoder) throws {
            if let text = try? decoder.singleValueContainer().decode(String.self) {
                texts = [text]
                return
            }
            var list = try decoder.unkeyedContainer()
            while !list.isAtEnd {
                if let block = try? list.decode(Block.self) {
                    blocks.append(block)
                    if block.type == "text", let text = block.text { texts.append(text) }
                } else {
                    _ = try list.decode(Anything.self)
                }
            }
        }
    }
}

// MARK: - Codex

/// Codex's rollout lines: `{ timestamp, type, payload }`. `session_meta` and `turn_context` give the working
/// directory (and whether the session is a subagent's); `response_item` carries messages, tool calls and
/// their results; `event_msg` the client's events (requests, task start and end, approvals asked, patches).
/// The first rollouts (2025) had no time on their lines: they give nothing.
enum CodexLog {
    /// Lines that carry no work (settings, token counts, the tools offered).
    static let quiet: Set<String> = [
        "token_count", "thread_settings_applied", "additional_tools", "configuration_update", "world_state",
    ]

    static func parse(_ data: Data) -> AgentLine? {
        guard let entry = try? JSONDecoder().decode(Entry.self, from: data), let payload = entry.payload else {
            return nil
        }
        var line = AgentLine(at: entry.timestamp.flatMap(LogDate.parse))
        switch entry.type {
        case "session_meta":
            line.cwd = payload.cwd
            line.isSidechain = payload.isSubagent
        case "turn_context":
            line.cwd = payload.cwd
        case "response_item":
            switch payload.type {
            case "message":
                switch payload.role {
                case "user":
                    line.startsTurn = true
                    line.request = payload.userTexts.lazy.compactMap(Request.clean).first
                    line.byYou = !payload.userTexts.isEmpty
                case "assistant": line.isStep = true
                default: return nil
                }
            case let type? where !quiet.contains(type):
                line.isStep = true
                line.files = Patch.files(in: payload.input) + Patch.files(in: payload.arguments)
            default:
                return nil
            }
        case "event_msg":
            switch payload.type {
            case "user_message":
                line.startsTurn = true
                line.byYou = true
                line.request = payload.message.flatMap(Request.clean)
            case "task_started":
                line.startsTurn = true
            case "item_completed":
                // The request itself comes as a response item too.
                guard payload.item?.type != "UserMessage" else { return nil }
                line.isStep = true
                line.files = payload.item?.changes ?? []
            case let type? where type.hasSuffix("approval_request"):
                line.isStep = true
                line.asksApproval = true
            case let type? where !quiet.contains(type):
                line.isStep = true
                line.files = payload.changes ?? []
            default:
                return nil
            }
        default:
            return nil
        }
        return line
    }

    struct Entry: Decodable {
        var timestamp: String?
        var type: String?
        var payload: Payload?

        enum CodingKeys: String, CodingKey { case timestamp, type, payload }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            timestamp = c.lenient(String.self, .timestamp)
            type = c.lenient(String.self, .type)
            payload = c.lenient(Payload.self, .payload)
        }
    }

    struct Payload: Decodable {
        var type: String?
        var role: String?
        var cwd: String?
        var isSubagent = false
        /// The texts of a user message that the user wrote (not instructions the client added).
        var userTexts: [String] = []
        var message: String?
        /// A custom tool's input (`apply_patch`), a function call's arguments.
        var input: String?
        var arguments: String?
        var item: Item?
        /// Paths a patch changed.
        var changes: [String]?

        struct Item: Decodable {
            var type: String?
            var changes: [String]?
            enum CodingKeys: String, CodingKey { case type, changes }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                type = c.lenient(String.self, .type)
                changes = c.lenient([String: Anything].self, .changes).map { Array($0.keys).sorted() }
            }
        }

        enum CodingKeys: String, CodingKey {
            case type, role, cwd, source, message, input, arguments, item, changes, content
            case parentThread = "parent_thread_id"
            case metadata = "internal_chat_message_metadata_passthrough"
        }

        private struct Text: Decodable {
            var type: String?
            var text: String?
        }
        private struct Metadata: Decodable {
            var items: [Item]?
            struct Item: Decodable {
                var provenance: Provenance?
                struct Provenance: Decodable { var type: String? }
            }
            enum CodingKeys: String, CodingKey { case items = "content_item_metadata" }
        }
        /// `source` is a string ("cli", "vscode") or, for a subagent, `{ "subagent": … }`.
        private struct Source: Decodable {
            var isSubagent = false
            private struct Key: CodingKey {
                var stringValue: String
                var intValue: Int? { nil }
                init(stringValue: String) { self.stringValue = stringValue }
                init?(intValue: Int) { nil }
            }
            init(from decoder: Decoder) throws {
                isSubagent =
                    (try? decoder.container(keyedBy: Key.self))?.contains(Key(stringValue: "subagent")) ?? false
            }
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            type = c.lenient(String.self, .type)
            role = c.lenient(String.self, .role)
            cwd = c.lenient(String.self, .cwd)
            isSubagent =
                c.lenient(Source.self, .source)?.isSubagent == true || c.lenient(String.self, .parentThread) != nil
            message = c.lenient(String.self, .message)
            input = c.lenient(String.self, .input)
            arguments = c.lenient(String.self, .arguments)
            item = c.lenient(Item.self, .item)
            changes = c.lenient([String: Anything].self, .changes).map { Array($0.keys).sorted() }
            if role == "user" {
                let texts = c.lenient([Lossless<Text>].self, .content)?.map(\.value) ?? []
                let provenance = c.lenient(Metadata.self, .metadata)?.items
                userTexts = texts.enumerated().compactMap { index, part in
                    guard part?.type == "input_text" || part?.type == "text", let text = part?.text
                    else { return nil }
                    // When the client says where each part came from, only the user's count.
                    if let provenance, index < provenance.count, provenance[index].provenance?.type != "user" {
                        return nil
                    }
                    return Request.isInjected(text) ? nil : text
                }
            }
        }
    }

    /// The files a patch names: `*** Add File: path`, `*** Update File: path`, `*** Delete File: path`,
    /// `*** Move to: path`.
    enum Patch {
        static func files(in text: String?) -> [String] {
            // In a function call's arguments the patch is JSON inside JSON: its line breaks are still escaped.
            guard let text = text?.replacingOccurrences(of: "\\n", with: "\n"), text.contains("*** ") else {
                return []
            }
            let markers = ["*** Add File: ", "*** Update File: ", "*** Delete File: ", "*** Move to: "]
            return text.split(separator: "\n").compactMap { line in
                let line = line.trimmingCharacters(in: CharacterSet(charactersIn: "\\\"").union(.whitespaces))
                guard let marker = markers.first(where: line.hasPrefix) else { return nil }
                let path = line.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
                return path.isEmpty ? nil : path
            }
        }
    }
}

// MARK: - Shared

/// A user's request, made fit to keep: injected context left out, one line, cut short.
enum Request {
    static let limit = 100

    /// Nil when nothing the user typed remains (a command, an image, injected context).
    static func clean(_ text: String) -> String? {
        var text = strippingReminders(text)
        // Codex's IDE extension wraps the request in context.
        if let range = text.range(of: "## My request for Codex:") { text = String(text[range.upperBound...]) }
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard let first = words.first, first != "<", first != "[", !isInjected(words) else { return nil }
        return words.count > limit ? String(words.prefix(limit - 1)) + "…" : words
    }

    /// Instructions a client adds as if the user wrote them.
    static func isInjected(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("## My request for Codex:") { return false }
        return text.hasPrefix("<") || text.hasPrefix("# AGENTS.md") || text.hasPrefix("# Context from my IDE")
    }

    static func strippingReminders(_ text: String) -> String {
        var text = text
        while let open = text.range(of: "<system-reminder>") {
            guard let close = text.range(of: "</system-reminder>", range: open.upperBound..<text.endIndex) else {
                text.removeSubrange(open.lowerBound...)
                break
            }
            text.removeSubrange(open.lowerBound..<close.upperBound)
        }
        return text
    }
}

/// Times in the logs: ISO 8601, with or without fractions of a second.
enum LogDate {
    static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    static let whole = Date.ISO8601FormatStyle()

    static func parse(_ text: String) -> Date? {
        (try? fractional.parse(text)) ?? (try? whole.parse(text))
    }
}

/// Any JSON value, skipped.
struct Anything: Decodable {
    init(from decoder: Decoder) throws {}
}

/// An element of a list decoded on its own: one of an unexpected shape is nil, the list still reads.
struct Lossless<Value: Decodable>: Decodable {
    var value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

extension KeyedDecodingContainer {
    /// The value, or nil when it is missing or not of the expected shape.
    func lenient<T: Decodable>(_ type: T.Type, _ key: Key) -> T? { (try? decodeIfPresent(type, forKey: key)) ?? nil }
}

extension Data {
    func contains(_ text: String) -> Bool { range(of: Data(text.utf8)) != nil }
}

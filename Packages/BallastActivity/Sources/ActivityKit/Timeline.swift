import BallastCore
import Foundation

/// One line of what happened during a session, from this Mac or from a connected service.
public struct TimelineItem: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        /// An app, window or tab in front.
        case focus
        case edit
        case commit
        case meeting
        /// A coding agent working on its own (Claude Code, Codex), with what it was asked and did.
        case agent
        /// From a service connected to the server (GitHub, Linear, Slack…), with its provider.
        case connector(String)
    }

    public var start: Date
    public var end: Date
    public var kind: Kind
    /// The app, or the provider.
    public var subject: String
    /// The window title, the commit subject, the issue's title.
    public var detail: String

    public init(start: Date, end: Date? = nil, kind: Kind, subject: String, detail: String) {
        self.start = start
        self.end = max(end ?? start, start)
        self.kind = kind
        self.subject = subject
        self.detail = detail
    }

    /// What a connected service recorded, under its provider's name.
    public init(_ event: ConnectorEvent) {
        self.init(
            start: event.at, end: event.endAt, kind: .connector(event.provider), subject: event.provider,
            detail: event.title)
    }

    public init?(_ event: ActivityEvent) {
        let kind: Kind
        switch event.kind {
        case .focus: kind = .focus
        case .edit: kind = .edit
        case .commit: kind = .commit
        case .meeting: kind = .meeting
        case .agent:
            // A subagent's stretch with nothing to say adds no line; its time still counts elsewhere.
            guard event.title?.isEmpty == false else { return nil }
            kind = .agent
        case .away, .prompt: return nil
        }
        let subject = event.appName ?? event.hints.repository ?? event.hints.folder ?? event.source.rawValue
        var detail = event.title ?? ""
        if let host = event.host, !detail.localizedCaseInsensitiveContains(host) {
            detail = detail.isEmpty ? host : "\(detail) (\(host))"
        }
        if let branch = event.hints.branch, event.kind != .focus { detail += detail.isEmpty ? branch : " [\(branch)]" }
        self.init(start: event.start, end: event.end, kind: kind, subject: subject, detail: detail)
    }

    var isFocus: Bool { kind == .focus }
}

/// Condenses a session's activity into a few lines a model can read: noise dropped, repeats merged, bounded.
public enum Timeline {
    /// Shorter focus than this is noise (a glance at another app).
    static let glance: TimeInterval = 20
    /// Focus on the same app closer than this is one stretch.
    static let join: TimeInterval = 120

    public static func condense(_ items: [TimelineItem], limit: Int = 4000, zone: TimeZone = .current) -> String {
        var lines = merged(items).map { Line(item: $0.item, details: $0.details, zone: zone) }
        // Over the limit: drop the briefest focus first; commits, edits, meetings and services stay longest.
        var length = lines.reduce(0) { $0 + $1.text.count + 1 }
        if length > limit {
            let rank = { (line: Line) in (line.item.isFocus ? 0 : 1, line.weight) }
            let order = lines.indices.sorted { rank(lines[$0]) < rank(lines[$1]) }
            var dropped = Set<Int>()
            for index in order where length > limit && dropped.count < lines.count - 1 {
                dropped.insert(index)
                length -= lines[index].text.count + 1
            }
            lines = lines.indices.filter { !dropped.contains($0) }.map { lines[$0] }
        }
        let text = lines.map(\.text).joined(separator: "\n")
        return text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
    }

    /// Chronological stretches: brief focus dropped, consecutive focus on the same app joined with its distinct
    /// titles (the longest first), the same commit or service event once.
    static func merged(_ items: [TimelineItem]) -> [(item: TimelineItem, details: [String])] {
        var result: [(item: TimelineItem, details: [String: TimeInterval])] = []
        var seen = Set<String>()
        for item in items.sorted(by: { $0.start < $1.start }) {
            if item.isFocus && item.end.timeIntervalSince(item.start) < glance { continue }
            if !item.isFocus {
                guard seen.insert("\(item.kind)|\(item.subject)|\(item.detail)").inserted else { continue }
            }
            if item.isFocus, let last = result.last, last.item.isFocus, last.item.subject == item.subject,
                item.start.timeIntervalSince(last.item.end) <= join
            {
                result[result.count - 1].item.end = max(last.item.end, item.end)
                if !item.detail.isEmpty {
                    result[result.count - 1].details[item.detail, default: 0] += item.end.timeIntervalSince(item.start)
                }
                continue
            }
            result.append(
                (item, item.detail.isEmpty ? [:] : [item.detail: item.end.timeIntervalSince(item.start)]))
        }
        return result.map { entry in
            (entry.item, entry.details.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key))
        }
    }

    private struct Line {
        let item: TimelineItem
        let text: String
        let weight: TimeInterval

        init(item: TimelineItem, details: [String], zone: TimeZone) {
            self.item = item
            weight = item.end.timeIntervalSince(item.start)
            // Model-facing: always 24-hour "13:05", whatever this Mac's region formats.
            let style = Date.VerbatimFormatStyle(
                format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                timeZone: zone, calendar: Calendar(identifier: .gregorian))
            let when =
                item.end > item.start
                ? "\(item.start.formatted(style))–\(item.end.formatted(style))" : item.start.formatted(style)
            let label =
                switch item.kind {
                case .focus: item.subject
                case .edit: "files changed in \(item.subject)"
                case .commit: "commit in \(item.subject)"
                case .meeting: "meeting"
                case .agent: "\(item.subject) agent working"
                case .connector(let provider): provider
                }
            let shown = details.prefix(3).map { String($0.prefix(120)) }.joined(separator: " · ")
            text = shown.isEmpty ? "\(when) \(label)" : "\(when) \(label): \(shown)"
        }
    }
}

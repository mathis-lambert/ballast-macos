import Foundation

/// What waits on the user about billing, read from the statements and unbilled time the server last gave: a
/// statement to review, or unbilled time from a past month and no statement yet. The web app prepares and hands
/// statements off; the Mac only points there.
public enum BillingTodo: Sendable, Hashable, Identifiable {
    /// A draft to review before it's handed off.
    case review(Statement)
    /// Unbilled sessions from before this month. `month` ("YYYY-MM") when all of them are in that one past month;
    /// nil when they span several months or run into this one: `GET /time/unbilled` gives one total per client,
    /// so `hours` is then everything unbilled, not one month's.
    case prepare(clientId: UUID, clientName: String, month: String?, hours: String)

    public var id: String {
        switch self {
        case .review(let statement): "review.\(statement.id.uuidString.lowercased())"
        case .prepare(let client, _, let month, _):
            "prepare.\(client.uuidString.lowercased()).\(month ?? "unbilled")"
        }
    }

    /// Drafts first (latest period first), then one line per client without a draft whose unbilled time starts
    /// before `today`'s month ("YYYY-MM-DD", the business time zone's working day).
    public static func list(statements: [Statement], unbilled: [Unbilled], today: String) -> [BillingTodo] {
        let thisMonth = String(today.prefix(7))
        let drafts = statements.filter { $0.state == .draft }.sorted { $0.periodFrom > $1.periodFrom }
        let withDraft = Set(drafts.map(\.clientId))
        let prepare = unbilled.sorted { $0.clientName < $1.clientName }.compactMap { row -> BillingTodo? in
            let first = String(row.from.prefix(7))
            let last = String(row.to.prefix(7))
            guard first < thisMonth, !withDraft.contains(row.clientId) else { return nil }
            return .prepare(
                clientId: row.clientId, clientName: row.clientName, month: first == last ? first : nil,
                hours: row.hours)
        }
        return drafts.map(BillingTodo.review) + prepare
    }

    /// The todos to announce now, once per client and month (once a month for time over several months), and what
    /// was announced to remember: the keys still due, then the last 50 others, in the order they came.
    public static func announcing(_ todos: [BillingTodo], announced: [String], today: String)
        -> (new: [BillingTodo], announced: [String])
    {
        let due = todos.compactMap { todo -> (key: String, todo: BillingTodo)? in
            guard case .prepare(_, _, let month, _) = todo else { return nil }
            return (month == nil ? "\(todo.id).\(today.prefix(7))" : todo.id, todo)
        }
        let new = due.filter { !announced.contains($0.key) }
        let past = announced.filter { key in !due.contains { $0.key == key } }
        let kept = Set(past.suffix(50) + due.map(\.key))
        return (new.map(\.todo), (announced + new.map(\.key)).filter(kept.contains))
    }

    /// "2026-11" → the month's first day, for formatting its name.
    public static func firstDay(of month: String) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count >= 2 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts.count > 2 ? parts[2] : 1))
    }
}

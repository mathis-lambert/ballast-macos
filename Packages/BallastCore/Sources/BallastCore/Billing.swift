import Foundation

/// What waits on the user about billing, read from the statements and unbilled time the server last gave: a
/// statement to review, or a past month with unbilled time and no statement yet. The web app prepares and hands
/// statements off; the Mac only points there.
public enum BillingTodo: Sendable, Hashable, Identifiable {
    /// A draft to review before it's handed off.
    case review(Statement)
    /// A finished month with unbilled sessions: `month` is "YYYY-MM".
    case prepare(clientId: UUID, clientName: String, month: String, hours: String)

    public var id: String {
        switch self {
        case .review(let statement): "review.\(statement.id.uuidString.lowercased())"
        case .prepare(let client, _, let month, _): "prepare.\(client.uuidString.lowercased()).\(month)"
        }
    }

    /// Drafts first (latest period first), then one month to prepare per client without a draft: the earliest
    /// month before `today`'s ("YYYY-MM-DD", the business time zone's working day) that still has unbilled time.
    public static func list(statements: [Statement], unbilled: [Unbilled], today: String) -> [BillingTodo] {
        let thisMonth = String(today.prefix(7))
        let drafts = statements.filter { $0.state == .draft }.sorted { $0.periodFrom > $1.periodFrom }
        let withDraft = Set(drafts.map(\.clientId))
        let prepare = unbilled.sorted { $0.clientName < $1.clientName }.compactMap { row -> BillingTodo? in
            let month = String(row.from.prefix(7))
            guard month < thisMonth, !withDraft.contains(row.clientId) else { return nil }
            return .prepare(clientId: row.clientId, clientName: row.clientName, month: month, hours: row.hours)
        }
        return drafts.map(BillingTodo.review) + prepare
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

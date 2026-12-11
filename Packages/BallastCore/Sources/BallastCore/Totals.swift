import Foundation

/// Readings over the local mirror, so they stay right offline and include the running timer.
public enum Totals {
    /// Seconds per working day over `days` (working-day starts).
    public static func seconds(byDay days: [Date], entries: [TimeEntry], day: WorkingDay, now: Date = .now)
        -> [TimeInterval]
    {
        let keys = days.map(day.day(of:))
        var result = Array(repeating: TimeInterval(0), count: days.count)
        for entry in entries where entry.deletedAt == nil {
            if let index = keys.firstIndex(of: day.day(of: entry.startedAt)) { result[index] += entry.seconds(at: now) }
        }
        return result
    }

    public struct Unbilled: Sendable, Equatable {
        public var clientId: UUID
        public var seconds: TimeInterval
        /// Value per currency. Sessions created offline get their rate from the server; until then they count
        /// in `seconds` but not here, and `complete` is false.
        public var value: [String: Decimal]
        public var complete: Bool
        public var hours: Decimal { (Decimal(seconds) / 3600).rounded(2) }
    }

    /// Finished, billable sessions no invoice holds yet, per client (the server's `unbilledTime`).
    public static func unbilled(entries: [TimeEntry], projects: [Project]) -> [Unbilled] {
        let clientOf = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0.clientId) })
        var byClient: [UUID: Unbilled] = [:]
        for entry in entries
        where entry.deletedAt == nil && entry.endedAt != nil && entry.billable && entry.invoiceId == nil {
            guard let client = clientOf[entry.projectId] else { continue }
            var row = byClient[client] ?? Unbilled(clientId: client, seconds: 0, value: [:], complete: true)
            let seconds = entry.seconds()
            row.seconds += seconds
            if let rate = Decimal(string: entry.hourlyRate, locale: Locale(identifier: "en_US_POSIX")),
                !entry.currency.isEmpty
            {
                row.value[entry.currency, default: 0] += (Decimal(seconds) / 3600 * rate).rounded(2)
            } else {
                row.complete = false
            }
            byClient[client] = row
        }
        return byClient.values.sorted { $0.seconds > $1.seconds }
    }

    /// Billable seconds a contract's current period has used, from the period the server gave.
    public static func budgetSeconds(
        _ budget: BudgetUsage, entries: [TimeEntry], projects: [Project], day: WorkingDay, now: Date = .now
    ) -> TimeInterval {
        let ofContract = Set(
            projects.filter { $0.clientId == budget.clientId && (budget.projectId == nil || $0.id == budget.projectId) }
                .map(\.id))
        return entries.filter { entry in
            guard entry.deletedAt == nil, entry.billable, ofContract.contains(entry.projectId) else { return false }
            let d = day.day(of: entry.startedAt)
            return d >= budget.from && d <= budget.to
        }.reduce(0) { $0 + $1.seconds(at: now) }
    }
}

extension Decimal {
    public func rounded(_ scale: Int) -> Decimal {
        var value = self
        var result = Decimal()
        NSDecimalRound(&result, &value, scale, .plain)
        return result
    }
}

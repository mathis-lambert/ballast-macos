import Foundation

/// Geometry of the week calendar, ported from Timeit. A day column covers one working day, 05:00 to 05:00, so
/// positions are minutes since the working day started rather than since midnight.
public enum CalendarLayout {
    public static let minutesPerDay = 24 * 60

    /// Minutes since the start of the column at a vertical offset, snapped to the quarter hour.
    public static func quarterHour(atY y: Double, hourHeight: Double) -> Int {
        min(minutesPerDay, max(0, Int((y / hourHeight * 4).rounded()) * 15))
    }

    /// The minutes a vertical drag covers in a column: snapped, ordered, at least a quarter hour long.
    public static func drawnRange(fromY start: Double, toY end: Double, hourHeight: Double) -> ClosedRange<Int> {
        let a = quarterHour(atY: start, hourHeight: hourHeight)
        let b = quarterHour(atY: end, hourHeight: hourHeight)
        let lower = min(a, b, minutesPerDay - 15)
        return lower...max(a, b, lower + 15)
    }

    public struct Slot: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let column: Int
        public var columns: Int
    }

    /// Interval partitioning: adjacent sessions do not overlap, and every member of an overlapping cluster gets
    /// the same column count.
    public static func slots(for entries: [TimeEntry], now: Date) -> [Slot] {
        let sorted = entries.sorted {
            $0.startedAt == $1.startedAt ? $0.id.uuidString < $1.id.uuidString : $0.startedAt < $1.startedAt
        }
        var result: [Slot] = []
        var active: [(end: Date, column: Int)] = []
        var clusterStart = 0
        var clusterWidth = 0
        for entry in sorted {
            active.removeAll { $0.end <= entry.startedAt }
            if active.isEmpty {
                for index in clusterStart..<result.count { result[index].columns = clusterWidth }
                clusterStart = result.count
                clusterWidth = 0
            }
            let used = Set(active.map(\.column))
            let column = (0...).first { !used.contains($0) } ?? 0
            active.append((entry.endedAt ?? now, column))
            clusterWidth = max(clusterWidth, column + 1)
            result.append(Slot(id: entry.id, column: column, columns: 1))
        }
        for index in clusterStart..<result.count { result[index].columns = clusterWidth }
        return result
    }
}

/// A drag on a session in the calendar, snapped to quarter hours and days.
public struct CalendarMove: Equatable, Sendable {
    public var minutes: Int
    public var days: Int
    public var resizing: Bool

    /// Shortest session a resize can leave.
    public static let minimumDuration: TimeInterval = 15 * 60

    public init(minutes: Int, days: Int = 0, resizing: Bool = false) {
        self.minutes = minutes
        self.days = days
        self.resizing = resizing
    }

    /// Snaps a pointer translation, in points.
    public init(dx: Double, dy: Double, hourHeight: Double, dayWidth: Double, resizing: Bool) {
        self.init(
            minutes: Int((dy / hourHeight * 4).rounded()) * 15,
            days: resizing ? 0 : Int((dx / dayWidth).rounded()), resizing: resizing)
    }

    public var isNone: Bool { minutes == 0 && days == 0 }

    /// The session after the move. Resizing changes the end only; moving keeps the duration. Days are added on the
    /// calendar, so a move across a DST change keeps the time of day.
    public func applied(to entry: TimeEntry, calendar: Calendar) -> TimeEntry {
        guard let end = entry.endedAt else { return entry }
        var moved = entry
        if resizing {
            moved.endedAt = max(
                entry.startedAt.addingTimeInterval(Self.minimumDuration), end.addingTimeInterval(Double(minutes) * 60))
        } else {
            let day = calendar.date(byAdding: .day, value: days, to: entry.startedAt) ?? entry.startedAt
            moved.startedAt = day.addingTimeInterval(Double(minutes) * 60)
            moved.endedAt = moved.startedAt.addingTimeInterval(end.timeIntervalSince(entry.startedAt))
        }
        return moved
    }
}

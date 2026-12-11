import Foundation

/// Ballast's working day: it runs from 05:00 to 05:00 in the business time zone, so a session started after
/// midnight belongs to the evening before (`DAY_START` in the server's `core/time/zone.ts`).
public struct WorkingDay: Sendable {
    public static let startHour = 5
    public let calendar: Calendar

    public init(timeZone: TimeZone) {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = timeZone
        calendar.firstWeekday = 2
        calendar.locale = Locale(identifier: "en_US_POSIX")
        self.calendar = calendar
    }

    /// The civil day (`YYYY-MM-DD`) a session started at `date` belongs to.
    public func day(of date: Date) -> String {
        Self.civil(
            calendar.dateComponents(
                [.year, .month, .day], from: date.addingTimeInterval(-Double(Self.startHour) * 3600)))
    }

    /// The instant the working day `day` starts (05:00 local).
    public func start(of day: String) -> Date {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        let components = DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: Self.startHour)
        return calendar.date(from: components)!
    }

    /// The working day containing `date`, as an interval.
    public func interval(containing date: Date) -> DateInterval {
        let start = start(of: day(of: date))
        return DateInterval(start: start, end: calendar.date(byAdding: .day, value: 1, to: start)!)
    }

    /// Monday to Monday around the working day containing `date`.
    public func week(containing date: Date) -> DateInterval {
        let today = start(of: day(of: date))
        let weekday = calendar.component(.weekday, from: today)
        let back = (weekday + 5) % 7
        let monday = calendar.date(byAdding: .day, value: -back, to: today)!
        return DateInterval(start: monday, end: calendar.date(byAdding: .day, value: 7, to: monday)!)
    }

    /// The seven working-day starts of the week containing `date`.
    public func days(ofWeekContaining date: Date) -> [Date] {
        let monday = week(containing: date).start
        return (0..<7).map { calendar.date(byAdding: .day, value: $0, to: monday)! }
    }

    /// Days left in a civil period ending on `to` (inclusive), counted from `date`'s working day.
    public func daysLeft(until to: String, from date: Date = .now) -> Int {
        let end = start(of: to)
        let today = start(of: day(of: date))
        return max(0, (calendar.dateComponents([.day], from: today, to: end).day ?? 0) + 1)
    }

    static func civil(_ c: DateComponents) -> String {
        String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

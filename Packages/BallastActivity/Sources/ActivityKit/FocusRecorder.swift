import Foundation

/// Turns "what is in front now" into intervals: one when it changes, one every `cut` while it stays (so long
/// stretches reach the rules before they end), each ending at the last input when the user stopped touching
/// the Mac.
public struct FocusRecorder<Subject: Equatable & Sendable>: Sendable {
    public var cut: TimeInterval
    /// Input this recent still counts as presence.
    public var grace: TimeInterval
    public private(set) var current: (subject: Subject, since: Date)?

    public init(cut: TimeInterval = 5 * 60, grace: TimeInterval = 60) {
        self.cut = cut
        self.grace = grace
    }

    /// `subject` is in front from `now` (nil: nothing, the Mac asleep or locked). Returns the stretch that ended.
    public mutating func show(_ subject: Subject?, at now: Date, lastInput: Date) -> (Subject, DateInterval)? {
        if let current, let subject, current.subject == subject { return nil }
        let ended = finish(at: now, lastInput: lastInput)
        current = subject.map { ($0, now) }
        return ended
    }

    /// Called now and then: closes the stretch when it has lasted `cut`, and starts the next at once.
    public mutating func tick(at now: Date, lastInput: Date) -> (Subject, DateInterval)? {
        guard let current, now.timeIntervalSince(current.since) >= cut else { return nil }
        let ended = finish(at: now, lastInput: lastInput)
        self.current = (current.subject, now)
        return ended
    }

    private func finish(at now: Date, lastInput: Date) -> (Subject, DateInterval)? {
        guard let current else { return nil }
        let end = max(current.since, min(now, lastInput.addingTimeInterval(grace)))
        guard end > current.since else { return nil }
        return (current.subject, DateInterval(start: current.since, end: end))
    }
}

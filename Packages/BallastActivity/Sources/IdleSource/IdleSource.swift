import ActivityKit
import Foundation
import SourceSupport

extension SourceID {
    public static let idle = SourceID("idle")
}

/// Time away from the Mac: how long ago the last input happened (never what it was), the screen locking and
/// the Mac sleeping. Reports a stretch away when the user is back, if it lasted two minutes or more; the rules
/// decide what is worth asking. While the user is there, one alarm is set for when they would count as away;
/// only while away is the last input checked every half minute, to see them come back.
@MainActor
public final class IdleSource: ActivitySource {
    public static let id = SourceID.idle
    public static let permissions: [Permission] = []

    /// Shorter breaks aren't reported.
    private let minimum: TimeInterval = 2 * 60
    private var away: (since: Date, reason: AwayReason)?
    private var presence: Presence?
    private var alarm: Alarm?
    private var poll: Heartbeat?
    private var continuation: AsyncStream<ActivityEvent>.Continuation?

    public init(context: SourceContext) {}

    public func start() -> AsyncStream<ActivityEvent> {
        AsyncStream { continuation in
            self.continuation = continuation
            presence = Presence(
                away: { [weak self] reason in
                    guard let self else { return }
                    // Locked after a while without input: away since the last input.
                    leave(since: away?.since ?? .now, reason)
                },
                back: { [weak self] in self?.back(at: .now) })
            alarm = Alarm { [weak self] in self?.check() }
            check()
            continuation.onTermination = { _ in Task { @MainActor in self.stop() } }
        }
    }

    private func check() {
        let quiet = Input.quietSeconds()
        if let away {
            if quiet < 30, away.reason == .noInput { back(at: Date.now.addingTimeInterval(-quiet)) }
        } else if quiet >= minimum {
            leave(since: Date.now.addingTimeInterval(-quiet), .noInput)
        } else {
            alarm?.set(at: Date.now.addingTimeInterval(minimum - quiet), tolerance: 15)
        }
    }

    private func leave(since: Date, _ reason: AwayReason) {
        away = (since, reason)
        alarm?.cancel()
        if poll == nil { poll = Heartbeat(every: 30) { [weak self] in self?.check() } }
    }

    private func back(at end: Date) {
        poll = nil
        if let away, end.timeIntervalSince(away.since) >= minimum {
            continuation?.yield(
                ActivityEvent(
                    source: Self.id, kind: .away, start: away.since, end: end, hints: Hints(away: away.reason)))
        }
        away = nil
        check()
    }

    private func stop() {
        presence = nil
        alarm = nil
        poll = nil
        continuation = nil
    }
}

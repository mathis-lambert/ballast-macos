import ActivityKit
import Foundation
import SourceSupport

extension SourceID {
    public static let idle = SourceID("idle")
}

/// Time away from the Mac: how long ago the last input happened (never what it was), the screen locking and
/// the Mac sleeping. Reports a stretch away when the user is back, if it lasted two minutes or more; the rules
/// decide what is worth asking.
@MainActor
public final class IdleSource: ActivitySource {
    public static let id = SourceID.idle
    public static let permissions: [Permission] = []

    /// Shorter breaks aren't reported.
    private let minimum: TimeInterval = 2 * 60
    private var away: (since: Date, reason: AwayReason)?
    private var presence: Presence?
    private var heartbeat: Heartbeat?
    private var continuation: AsyncStream<ActivityEvent>.Continuation?

    public init(context: SourceContext) {}

    public func start() -> AsyncStream<ActivityEvent> {
        AsyncStream { continuation in
            self.continuation = continuation
            presence = Presence(
                away: { [weak self] reason in
                    guard let self else { return }
                    // Locked after a while without input: away since the last input.
                    away = (away?.since ?? .now, reason)
                },
                back: { [weak self] in self?.back(at: .now) })
            // No system event says "idle": read the seconds since the last input every half minute.
            heartbeat = Heartbeat(every: 30) { [weak self] in self?.check() }
            continuation.onTermination = { _ in Task { @MainActor in self.stop() } }
        }
    }

    private func check() {
        let quiet = Input.quietSeconds()
        if quiet >= minimum, away == nil {
            away = (Date.now.addingTimeInterval(-quiet), .noInput)
        } else if quiet < 30, let away, away.reason == .noInput {
            back(at: Date.now.addingTimeInterval(-quiet))
        }
    }

    private func back(at end: Date) {
        defer { away = nil }
        guard let away, end.timeIntervalSince(away.since) >= minimum else { return }
        continuation?.yield(
            ActivityEvent(source: Self.id, kind: .away, start: away.since, end: end, hints: Hints(away: away.reason)))
    }

    private func stop() {
        presence?.stop()
        heartbeat?.stop()
        presence = nil
        heartbeat = nil
        continuation = nil
    }
}

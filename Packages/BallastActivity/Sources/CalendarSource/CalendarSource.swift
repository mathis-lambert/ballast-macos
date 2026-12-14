import ActivityKit
import EventKit
import SourceSupport

extension SourceID {
    public static let calendar = SourceID("calendar")
}

/// Calendar events (EventKit) of the last days: times and titles of timed events, never all-day ones. Read when
/// the calendar changes (coalesced) and when the next meeting ends; only what is new or changed is sent on.
/// Which meetings are worth a suggestion is Review's rule.
@MainActor
public final class CalendarSource: ActivitySource {
    public static let id = SourceID.calendar
    public static let permissions: [Permission] = [.calendars]

    private let store = EKEventStore()
    private var observer: NSObjectProtocol?
    private var pending: Task<Void, Never>?
    private var nextEnd: Alarm?
    /// What was last sent, by key: an event is sent again only when it changed.
    private var sent: [String: ActivityEvent] = [:]

    public init(context: SourceContext) {}

    public func start() -> AsyncStream<ActivityEvent> {
        AsyncStream { continuation in
            let read: @MainActor () -> Void = { [weak self] in
                guard let self, EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return }
                for event in changedEvents() { continuation.yield(event) }
            }
            nextEnd = Alarm(read)
            read()
            observer = NotificationCenter.default.addObserver(
                forName: .EKEventStoreChanged, object: store, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    // Syncing calendars send these in bursts: read once they stop.
                    self?.pending?.cancel()
                    self?.pending = Task {
                        try? await Task.sleep(for: .seconds(30))
                        if !Task.isCancelled { read() }
                    }
                }
            }
            continuation.onTermination = { _ in Task { @MainActor in self.stop() } }
        }
    }

    /// Timed events that started in the lookback window and differ from what was sent; sets the alarm for the
    /// next end, when a meeting becomes reviewable.
    private func changedEvents() -> [ActivityEvent] {
        let now = Date.now
        let predicate = store.predicateForEvents(
            withStart: now.addingTimeInterval(-ActivityEngine.lookback), end: now.addingTimeInterval(86_400),
            calendars: nil)
        let timed = store.events(matching: predicate).filter { !$0.isAllDay }
        if let next = timed.map(\.endDate).filter({ $0 > now }).min() {
            nextEnd?.set(at: next.addingTimeInterval(60), tolerance: 120)
        }
        var changed: [ActivityEvent] = []
        for event in timed where event.startDate <= now {
            let id = event.calendarItemIdentifier
            let key = "cal:\(id):\(Int(event.startDate.timeIntervalSince1970))"
            if let known = sent[key], known.end == event.endDate, known.title == event.title { continue }
            let activity = ActivityEvent(
                source: Self.id, kind: .meeting, start: event.startDate, end: event.endDate, title: event.title,
                key: key, occurrence: Occurrence(scope: "cal", id: id))
            sent[key] = activity
            changed.append(activity)
        }
        return changed
    }

    private func stop() {
        pending?.cancel()
        nextEnd = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}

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

    private let context: SourceContext
    private let store = EKEventStore()
    private var continuation: AsyncStream<ActivityEvent>.Continuation?
    private var observer: NSObjectProtocol?
    private var pending: Task<Void, Never>?
    private var nextEnd: Alarm?
    /// What was last sent, by key: an event is sent again only when it changed.
    private var sent: [String: ActivityEvent] = [:]

    public init(context: SourceContext) {
        self.context = context
    }

    public func start() -> AsyncStream<ActivityEvent> {
        AsyncStream { continuation in
            self.continuation = continuation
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
        }
    }

    /// Timed events that started in the lookback window, outside any pause, and differ from what was sent; sets the alarm for the
    /// next end, when a meeting becomes reviewable.
    private func changedEvents() -> [ActivityEvent] {
        let now = Date.now
        let predicate = store.predicateForEvents(
            withStart: now.addingTimeInterval(-ActivityEngine.lookback), end: now.addingTimeInterval(86_400),
            calendars: nil)
        // EventKit declares these never nil, but a subscribed calendar's event may miss any of them.
        let timed = store.events(matching: predicate).compactMap { event -> (String, ActivityEvent)? in
            guard !event.isAllDay, let start = event.startDate as Date?, let end = event.endDate as Date?, start <= end,
                let id = event.calendarItemIdentifier as String?
            else { return nil }
            let key = "cal:\(id):\(Int(start.timeIntervalSince1970))"
            return (
                key,
                ActivityEvent(
                    source: Self.id, kind: .meeting, start: start, end: end, title: event.title as String? ?? "",
                    key: key, occurrence: Occurrence(scope: "cal", id: id))
            )
        }
        if let next = timed.map(\.1.end).filter({ $0 > now }).min() {
            nextEnd?.set(at: next.addingTimeInterval(60), tolerance: 120)
        }
        var changed: [ActivityEvent] = []
        for (key, event) in timed where event.start <= now && !context.wasPaused(during: event.interval) {
            if let known = sent[key], known.end == event.end, known.title == event.title { continue }
            sent[key] = event
            changed.append(event)
        }
        return changed
    }

    public func stop() {
        pending?.cancel()
        nextEnd = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        continuation?.finish()
    }
}

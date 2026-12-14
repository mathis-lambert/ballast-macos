import ActivityKit
import EventKit
import SourceSupport

extension SourceID {
    public static let calendar = SourceID("calendar")
}

/// The last 7 days' calendar events (EventKit): times and titles of timed events of 15 minutes or more that
/// have ended. Read when the calendar changes (coalesced) and every half hour.
@MainActor
public final class CalendarSource: ActivitySource {
    public static let id = SourceID.calendar
    public static let permissions: [Permission] = [.calendars]

    private let store = EKEventStore()
    private var heartbeat: Heartbeat?
    private var observer: NSObjectProtocol?
    private var pending: Task<Void, Never>?

    public init(context: SourceContext) {}

    public func start() -> AsyncStream<ActivityEvent> {
        AsyncStream { continuation in
            let read: @MainActor () -> Void = { [weak self] in
                guard let self, EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return }
                for event in events() { continuation.yield(event) }
            }
            read()
            heartbeat = Heartbeat(every: 30 * 60, read)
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

    private func events() -> [ActivityEvent] {
        let now = Date.now
        let predicate = store.predicateForEvents(
            withStart: now.addingTimeInterval(-7 * 86_400), end: now, calendars: nil)
        return store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.endDate.timeIntervalSince($0.startDate) >= 15 * 60 && $0.endDate <= now }
            .map { event in
                ActivityEvent(
                    source: Self.id, kind: .meeting, start: event.startDate, end: event.endDate,
                    title: event.title?.trimmingCharacters(in: .whitespaces),
                    key: "cal:\(event.calendarItemIdentifier):\(Int(event.startDate.timeIntervalSince1970))")
            }
    }

    private func stop() {
        heartbeat?.stop()
        heartbeat = nil
        pending?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}

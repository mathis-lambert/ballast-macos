import ActivityKit
import ActivityStore
import AgentSessionSource
import AppKit
import BallastCore
import OSLog
import Observation
import Permissions
import SourceSupport
import Summarization
import SwiftUI

private let log = Logger(subsystem: "fr.mathislambert.Ballast", category: "activity")

/// A start the engine proposes, shown in the panel, the palette and a notification until the user answers or
/// the activity stops: a project's activity, or work for a while without a timer (`untracked`).
struct ActivityPrompt: Identifiable, Equatable {
    let proposal: StartProposal
    let untracked: Bool
    var id: String { untracked ? "untracked" : "start" }
}

/// A description proposed for a session that just stopped.
struct DescriptionReview: Identifiable, Equatable {
    enum State: Equatable {
        case writing
        case ready(SessionSummary, by: SummarizerKind)
    }
    let entry: TimeEntry
    var state: State
    var id: UUID { entry.id }
}

/// Wires activity together: runs the sources the user turned on (from the registry), filters what they see
/// through the exclusions, stores it, feeds the engine and surfaces what it proposes in the panel, the palette
/// and notifications; proposes a description when a timer stops. No rules live here (they are in ActivityKit)
/// and nothing is written but events: suggestions and sessions go through `AppModel`.
@MainActor @Observable
final class ActivityCenter {
    let registry = SourceRegistry.standard
    private(set) var preferences: ActivityPreferences
    private(set) var prompts: [ActivityPrompt] = []
    private(set) var review: DescriptionReview?
    private(set) var observations: [ObservedActivity] = []
    private(set) var permissions: [Permission: PermissionStatus] = [:]
    private(set) var onDeviceUnavailability: SummarizerUnavailability?
    /// Why the server can't write descriptions now (signed out, or no model on it).
    private(set) var serverUnavailability: SummarizerUnavailability?
    /// The services connected to the server; nil until read (or signed out).
    private(set) var connectors: [Connector]?
    /// For Settings, read when it shows: the last events, and when each work folder last saw activity.
    private(set) var latestEvents: [ActivityEvent] = []
    private(set) var folderActivity: [String: Date] = [:]
    /// What the coding agents did today, merged across their sessions, for the panel.
    private(set) var agentLanes: [AgentTime.Lane] = []
    /// Set by the panel while it shows, so suggestions don't also arrive as notifications.
    var panelVisible = false

    @ObservationIgnored private let model: AppModel
    @ObservationIgnored let store: ActivityStore
    @ObservationIgnored private let notifier = Notifier()
    @ObservationIgnored private let summarizers: Summarizers
    @ObservationIgnored private let server: ServerSummarizer
    @ObservationIgnored private var engine: ActivityEngine
    /// The folders and rules as the engine reads them, rebuilt when they change, not per event.
    @ObservationIgnored private var attribution: Attribution
    /// The sources reading now, each with the task that takes its events in.
    @ObservationIgnored private var reading: [(source: any ActivitySource, task: Task<Void, Never>)] = []
    @ObservationIgnored private var heartbeat: Heartbeat?
    /// Events waiting to be stored together, a few seconds at most.
    @ObservationIgnored private var unsaved: [ActivityEvent] = []
    @ObservationIgnored private var flush: Alarm?
    /// Events per source since the observed log was last written.
    @ObservationIgnored private var counts: [SourceID: Int] = [:]
    @ObservationIgnored private var lastLog = Date.now
    /// A meeting or a commit was recorded, or a session changed, since review last ran.
    @ObservationIgnored private var reviewIsDue = true
    @ObservationIgnored private var lastReview = Date.distantPast
    @ObservationIgnored private var lastPurge = Date.distantPast
    @ObservationIgnored private var lastAgentTime = Date.distantPast
    @ObservationIgnored private let live: Bool

    /// `live` false (snapshots) reads nothing and leaves the stored preferences alone.
    init(model: AppModel, store: ActivityStore, live: Bool = true) {
        self.model = model
        self.store = store
        self.live = live
        let preferences = ActivityPreferences.load(migrating: live)
        self.preferences = preferences
        engine = ActivityEngine(configuration: preferences.engine)
        attribution = preferences.attribution
        server = ServerSummarizer { @MainActor [weak model] in model?.api }
        summarizers = Summarizers(onDevice: OnDeviceSummarizer(), server: server)
        observations = (try? store.observations()) ?? []
        guard live else { return }
        model.sessionEnded = { [weak self] in self?.sessionEnded($0) }
        notifier.answered = { [weak self] id, action in self?.answer(id, action) }
        flush = Alarm { [weak self] in self?.save() }
        heartbeat = Heartbeat(every: 60) { [weak self] in self?.tick() }
        restartSources()
        tick()
    }

    // MARK: Preferences

    func update(_ change: (inout ActivityPreferences) -> Void) {
        var next = preferences
        change(&next)
        guard next != preferences else { return }
        let restart =
            next.sources != preferences.sources || next.folders != preferences.folders
            || next.exclusions != preferences.exclusions || next.pausedUntil != preferences.pausedUntil
        let added = next.sources.subtracting(preferences.sources)
        preferences = next
        attribution = preferences.attribution
        if live { preferences.save() }
        engine.configuration = preferences.engine
        if restart { restartSources() }
        if !added.isEmpty { Task { await askPermissions(for: added) } }
    }

    /// A preference as a binding, for Settings.
    func binding<Value>(_ key: WritableKeyPath<ActivityPreferences, Value>) -> Binding<Value> {
        Binding(get: { self.preferences[keyPath: key] }, set: { value in self.update { $0[keyPath: key] = value } })
    }

    func isOn(_ source: SourceID) -> Bool { preferences.sources.contains(source) }

    func set(_ source: SourceID, _ on: Bool) {
        update { if on { $0.sources.insert(source) } else { $0.sources.remove(source) } }
    }

    func pause(for duration: TimeInterval?) {
        update { $0.pause(for: duration) }
        if duration != nil { clearPrompts() }
    }

    /// The first time a source is turned on, macOS asks for what it needs (and for notifications).
    private func askPermissions(for sources: Set<SourceID>) async {
        let needed = sources.compactMap(registry.entry).flatMap(\.permissions).filter(Permissions.asksWhenEnabled)
        for permission in needed + [.notifications] where await Permissions.status(permission) == .notDetermined {
            await Permissions.request(permission)
        }
        await refreshPermissions()
    }

    // MARK: Sources

    /// Starts the sources that are on (stopping the others), each in its own task; reads nothing while paused.
    private func restartSources() {
        stopSources()
        guard live, !preferences.isPaused() else { return }
        let context = preferences.context
        for entry in registry.entries where preferences.sources.contains(entry.id) {
            let source = entry.make(context)
            let stream = source.start()
            let task = Task { [weak self] in
                for await event in stream { self?.consume(event) }
            }
            reading.append((source, task))
        }
    }

    /// Stops the sources; what they still held is taken in soon after (`discarding`: dropped). Returns the tasks
    /// that take it in.
    @discardableResult
    private func stopSources(discarding: Bool = false) -> [Task<Void, Never>] {
        let stopping = reading
        reading = []
        for (source, task) in stopping {
            if discarding { task.cancel() }
            source.stop()
        }
        return stopping.map(\.task)
    }

    /// The app is quitting: stops the sources and stores everything they read.
    func finish() async {
        for task in stopSources() { await task.value }
        save()
    }

    /// The engine sees each event at once; the store gets them a few seconds later, together.
    private func consume(_ event: ActivityEvent) {
        guard !preferences.exclusions.excludes(event) else { return }
        unsaved.append(event)
        if unsaved.count == 1 { flush?.set(at: .now.addingTimeInterval(5), tolerance: 5) }
        counts[event.source, default: 0] += 1
        if event.kind == .meeting || event.kind == .commit { reviewIsDue = true }
        // What a source hands over as a pause stops it is from before: stored, but nothing is proposed.
        guard !preferences.isPaused() else { return }
        handle(engine.ingest(event, context: context, now: .now))
    }

    private func save() {
        guard !unsaved.isEmpty else { return }
        do {
            try store.record(unsaved)
        } catch {
            log.error("recording events failed")
        }
        unsaved = []
    }

    private var context: ActivityEngine.Context {
        let catalog = model.catalog
        return .init(
            running: model.running, attribution: attribution, history: model.recent, day: model.workingDay,
            lastInput: Input.lastInput(), clientOf: { catalog.client(ofProject: $0) })
    }

    /// Every minute: the rules that depend on time, the end of a pause, then rarer chores.
    private func tick() {
        if let until = preferences.pausedUntil, until <= .now { update { $0.pausedUntil = nil } }
        handle(engine.tick(context: context, now: .now))
        if model.running != nil || engine.span == nil { clearPrompts() }
        if Date.now.timeIntervalSince(lastLog) >= 15 * 60 { writeLog() }
        if panelVisible { refreshAgentLanes() }
        if Date.now.timeIntervalSince(lastAgentTime) >= 5 * 60 { recordAgentTime() }
        announceFinishedMonths()
        let sinceReview = Date.now.timeIntervalSince(lastReview)
        let configuration = engine.configuration
        if reviewIsDue && sinceReview >= configuration.reviewsEvery || sinceReview >= configuration.reviewsAtLeastEvery
        {
            reviewUncovered()
        }
        if Date.now.timeIntervalSince(lastPurge) >= 6 * 3600 {
            lastPurge = .now
            try? store.purge(before: .now.addingTimeInterval(-Double(preferences.retentionDays) * 86_400))
        }
    }

    // MARK: Proposals

    private func handle(_ proposals: [Proposal]) {
        var suggestions: [Suggestion] = []
        for proposal in proposals {
            switch proposal {
            case .start(let start): show(ActivityPrompt(proposal: start, untracked: false))
            case .untracked(let start): show(ActivityPrompt(proposal: start, untracked: true))
            case .idle(var suggestion, let reason):
                suggestion.detail =
                    switch reason {
                    case .noInput: String(localized: "No input")
                    case .screenLocked: String(localized: "Screen locked")
                    case .asleep: String(localized: "Mac asleep")
                    }
                suggestions.append(worded(suggestion))
            case .longTimer(var suggestion):
                suggestion.detail = String(
                    localized: "Still running since \(Display.dayAndTime(suggestion.start, zone: model.timeZone))")
                suggestions.append(worded(suggestion))
            }
        }
        model.propose(suggestions)
    }

    /// A session without a description still needs a title.
    private func worded(_ suggestion: Suggestion) -> Suggestion {
        var suggestion = suggestion
        if suggestion.title.isEmpty { suggestion.title = String(localized: "No description") }
        return suggestion
    }

    private func show(_ prompt: ActivityPrompt) {
        prompts.removeAll { $0.id == prompt.id }
        prompts.append(prompt)
        guard !isOnScreen else { return }
        notifier.post(prompt.id, .start, title: headline(prompt), body: action(prompt))
    }

    private var isOnScreen: Bool { panelVisible || PaletteWindow.shared.isVisible }

    /// The project a prompt starts: its own, or a whole client's usual one (`ProjectCatalog`); nil when there is
    /// none to infer.
    func project(of prompt: ActivityPrompt) -> UUID? {
        prompt.proposal.target.flatMap(model.catalog.project(for:))
    }

    /// "Activity in Hybird since 14:05", "Activity in Hybird · Ellie since 14:05", "Working 45 min without a
    /// timer".
    func headline(_ prompt: ActivityPrompt) -> String {
        if prompt.untracked {
            let minutes = Int(Date.now.timeIntervalSince(prompt.proposal.since) / 60)
            return String(localized: "Working \(minutes) min without a timer")
        }
        let since = Display.time(prompt.proposal.since, zone: model.timeZone)
        return String(localized: "Activity in \(model.label(prompt.proposal.target)) since \(since)")
    }

    /// Under the headline: the folder the activity is in, or the project a reminder would start.
    func detail(_ prompt: ActivityPrompt) -> String {
        if prompt.untracked { return project(of: prompt).map(model.label) ?? String(localized: "No project") }
        return prompt.proposal.folder.map { String(localized: "In the \($0) folder") }
            ?? model.label(prompt.proposal.target)
    }

    /// A connected service's name as the server gives it, else its identifier.
    func providerName(_ id: String) -> String { connectors?.first { $0.id == id }?.name ?? id }

    /// "Start from 14:05".
    func action(_ prompt: ActivityPrompt) -> String {
        String(localized: "Start from \(Display.time(prompt.proposal.since, zone: model.timeZone))")
    }

    /// Starts the timer from when the work began. With no project to infer, opens the session form on a timer
    /// running since then, to pick one; returns false then (the form is open).
    @discardableResult
    func accept(_ prompt: ActivityPrompt) -> Bool {
        clearPrompts()
        guard let projectId = project(of: prompt) else {
            var request = EntryEditorRequest()
            request.start = prompt.proposal.since
            request.running = true
            model.present.editor(request)
            return false
        }
        model.start(projectId: projectId, at: prompt.proposal.since, announce: !panelVisible)
        return true
    }

    func notNow(_ prompt: ActivityPrompt) {
        engine.holdBack(prompt.proposal, untracked: prompt.untracked, now: .now)
        prompts.removeAll { $0.id == prompt.id }
        notifier.remove(prompt.id)
    }

    private func clearPrompts() {
        for prompt in prompts { notifier.remove(prompt.id) }
        if !prompts.isEmpty { prompts = [] }
    }

    private func answer(_ id: String, _ action: Notifier.Action) {
        if id.hasPrefix(Self.billingNotification) {
            let todo = model.billing.first { Self.billingNotification + $0.id == id }
            if action != .dismiss, let todo { model.open(todo) }
            return
        }
        if action == .open { return PaletteWindow.shared.show() }
        if let prompt = prompts.first(where: { $0.id == id }) {
            if action == .primary { accept(prompt) } else { notNow(prompt) }
        } else if let review, id == Self.describeNotification {
            if action == .dismiss { return skip() }
            if case .ready(let summary, _) = review.state { accept(review, title: summary.title) }
        }
    }

    // MARK: Review: calendar events and commits without a session

    private func reviewUncovered() {
        lastReview = .now
        reviewIsDue = false
        save()
        let window = DateInterval(start: .now.addingTimeInterval(-ActivityEngine.lookback), end: .now)
        guard
            let events = try? store.events(in: window, kinds: [.meeting, .commit])
                .filter({ preferences.sources.contains($0.source) }),
            let entries = try? model.store.entries(
                in: DateInterval(start: window.start.addingTimeInterval(-86_400), end: window.end))
        else { return }
        let found = Review.uncovered(events, entries: entries, attribution: attribution, catalog: model.catalog)
        model.reviewed(
            found.map { work in
                let words = registry.entry(work.source)?.words(for: work) ?? (title: work.title, detail: "")
                return work.suggestion(title: words.title, detail: words.detail)
            }, sources: preferences.sources, since: window.start)
    }

    // MARK: Observed log and what was recorded

    /// One line per source that read something since the last lines.
    private func writeLog() {
        lastLog = .now
        let lines = counts.sorted(by: { $0.key.rawValue < $1.key.rawValue }).filter { $0.value > 0 }.map {
            source, count in
            let name = registry.entry(source)?.title ?? source.rawValue
            return ObservedActivity(source: source, summary: String(localized: "\(name): \(count) events"))
        }
        counts = [:]
        guard !lines.isEmpty else { return }
        try? store.observe(lines)
        let latest = (try? store.observations()) ?? []
        if latest != observations { observations = latest }
    }

    /// Reads what Settings shows of the recorded activity.
    func loadRecorded() {
        save()
        latestEvents = (try? store.latestEvents(limit: 50)) ?? []
        folderActivity = (try? store.lastActivity(in: preferences.folders)) ?? [:]
    }

    /// Today's agent time per agent (from the sources that are on), merged across sessions.
    func refreshAgentLanes() {
        guard live else { return }
        save()
        let today = model.workingDay.interval(containing: .now)
        let events = ((try? store.events(in: today, kinds: [.agent, .prompt])) ?? [])
            .filter { preferences.sources.contains($0.source) }
        let lanes = AgentTime.lanes(events, in: DateInterval(start: today.start, end: max(today.start, .now)))
        if lanes != agentLanes { agentLanes = lanes }
    }

    /// Sends what the agents worked alone, per project, as agent sessions: today and yesterday's working days,
    /// up to a stretch's gap ago (a stretch that recent may still grow). Only time in work folders linked to a
    /// project or a client counts; the title is the agents' names, never what was asked.
    func recordAgentTime() {
        guard live, model.isSignedIn, preferences.sources.contains(.agentSessions), !preferences.isPaused() else {
            return
        }
        lastAgentTime = .now
        save()
        let today = model.workingDay.interval(containing: .now)
        let window = DateInterval(start: today.start.addingTimeInterval(-86_400), end: .now)
        // Overlap on both sides: a session that started before the window (an agent working overnight) still
        // covers its time in it.
        guard let events = try? store.events(in: window, kinds: [.agent, .prompt]),
            let yours = try? model.store.entries(overlapping: window),
            let existing = try? model.store.entries(overlapping: window, kind: .agent),
            let recordedHere = try? model.store.agentEntriesRecordedHere(),
            let settled = try? model.store.agentTimeSettled()
        else { return }
        let catalog = model.catalog
        let attribution = attribution
        let yourTime = yours.map { $0.interval() }
        let pieces = AgentTime.pieces(
            events.filter { $0.source == .agentSessions }, in: window, yours: yourTime,
            settled: .now.addingTimeInterval(-AgentTime.stretchGap)
        ) { event in
            attribution.target(for: event).flatMap(catalog.project(for:))
        }
        let plan = AgentTime.reconcile(
            pieces, existing: existing, recordedHere: recordedHere, settled: settled, yours: yourTime,
            window: window)
        model.recordAgentTime(save: plan.save, delete: plan.delete)
    }

    // MARK: Statements

    static let billingNotification = "billing."

    /// Once per client and month: a finished month with time to bill and no statement yet (or unbilled time over
    /// several months, once a month), from 9:00 in the business time zone.
    private func announceFinishedMonths() {
        guard live, model.isSignedIn else { return }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = model.timeZone
        guard calendar.component(.hour, from: .now) >= 9 else { return }
        let defaults = UserDefaults.standard
        let announced = defaults.stringArray(forKey: "announcedMonths") ?? []
        let due = BillingTodo.announcing(model.billing, announced: announced, today: model.workingDay.day(of: .now))
        if due.announced != announced { defaults.set(due.announced, forKey: "announcedMonths") }
        for todo in due.new {
            guard case .prepare(_, let client, let month, let hours) = todo else { continue }
            let duration = Display.duration(Display.seconds(hours: hours))
            notifier.post(
                Self.billingNotification + todo.id, .billing,
                title: month.map { String(localized: "\(client)’s \(Display.month($0)) is ready to bill") }
                    ?? String(localized: "\(client) has unbilled time"),
                body: month == nil
                    ? String(
                        localized:
                            "\(duration) unbilled over several months. Prepare a statement and hand it to your billing tool."
                    )
                    : String(
                        localized:
                            "\(duration) no statement holds yet. Prepare it and hand it to your billing tool."
                    ))
        }
    }

    /// Forgets the raw events, the observed log and every suggestion not accepted; sources that read logs
    /// after the fact forget where they stopped and read only what comes next.
    func clear() {
        stopSources(discarding: true)
        unsaved = []
        counts = [:]
        observations = []
        latestEvents = []
        folderActivity = [:]
        agentLanes = []
        for entry in registry.entries { entry.forget() }
        restartSources()
        model.clearActivity()
    }

    // MARK: Settings status

    func refreshPermissions() async {
        var all: [Permission] = [.notifications]
        for entry in registry.entries where preferences.sources.contains(entry.id) {
            all += entry.permissions.filter(Permissions.isApplicable)
        }
        var statuses: [Permission: PermissionStatus] = [:]
        for permission in all { statuses[permission] = await Permissions.status(permission) }
        if statuses != permissions { permissions = statuses }
        onDeviceUnavailability = await OnDeviceSummarizer().unavailability()
        serverUnavailability = await server.unavailability()
    }

    func request(_ permission: Permission) async {
        await Permissions.request(permission)
        await refreshPermissions()
    }

    func refreshConnectors() async {
        guard let api = model.api else {
            connectors = nil
            return
        }
        if let list = try? await api.connectors() { connectors = list }
    }

    /// Which summarizer writes now: the user's choice, or the default for this Mac.
    var summarizer: SummarizerKind {
        Summarizers.choice(preference: preferences.summarizer, onDevice: onDeviceUnavailability)
    }

    // MARK: Descriptions

    static let describeNotification = "describe"

    /// A timer stopped: its project's activity proposes nothing for a while, and a description is proposed.
    private func sessionEnded(_ entry: TimeEntry) {
        engine.timerStopped(
            projectId: entry.projectId, clientId: model.clientId(ofProject: entry.projectId), at: entry.endedAt ?? .now)
        clearPrompts()
        reviewIsDue = true
        guard preferences.describesOnStop, let end = entry.endedAt,
            end.timeIntervalSince(entry.startedAt) >= engine.configuration.describesAfter, !entry.isHeld
        else { return }
        review = DescriptionReview(entry: entry, state: .writing)
        Task { await describe(entry, until: end) }
    }

    /// Fetches what the request rests on (one read of the week's events, the connected services' events, the
    /// earlier sessions) and asks the summarizers.
    private func describe(_ entry: TimeEntry, until end: Date) async {
        save()
        let lookback = DateInterval(start: entry.startedAt.addingTimeInterval(-ActivityEngine.lookback), end: end)
        let events = (try? store.events(in: lookback)) ?? []
        let local = events.filter { $0.end >= entry.startedAt && $0.start < end }
        // Every service event of the session: the project's are picked here, rules or not.
        let remote = (try? await model.api?.activityEvents(in: DateInterval(start: entry.startedAt, end: end))) ?? []
        let earlier = ((try? model.store.entries(in: DateInterval(start: lookback.start, end: entry.startedAt))) ?? [])
            .filter { $0.id != entry.id }.suffix(30)
        let request = SummaryRequest(
            session: entry, clientId: model.clientId(ofProject: entry.projectId), end: end,
            project: model.label(entry.projectId),
            language: model.client(ofProject: entry.projectId)?.language ?? Locale.current.language.languageCode?
                .identifier ?? "en",
            local: local, remote: remote, earlier: EarlierSession.sessions(Array(earlier), events: events),
            zone: model.timeZone)
        let result = await summarizers.summarize(request, preference: preferences.summarizer)
        serverUnavailability = await server.unavailability()
        guard review?.entry.id == entry.id else { return }
        guard let (summary, by) = result else {
            review = nil
            return
        }
        review?.state = .ready(summary, by: by)
        if !isOnScreen {
            notifier.post(
                Self.describeNotification, .describe, title: String(localized: "Describe the session"),
                body: "\(summary.title)\n\(Display.duration(request.interval.duration)) · \(request.project)")
        }
    }

    /// Records the description through the model, on the session as it is now.
    func accept(_ review: DescriptionReview, title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        skip()
        guard !title.isEmpty, let current = model.current(review.entry), !current.isHeld else { return }
        model.rename(current, title)
    }

    /// Opens the session form with the proposal in it.
    func edit(_ review: DescriptionReview) {
        skip()
        guard let current = model.current(review.entry) else { return }
        var title: String?
        if case .ready(let summary, _) = review.state { title = summary.title }
        model.edit(current, title: title)
    }

    /// Drops the proposed description.
    func skip() {
        review = nil
        notifier.remove(Self.describeNotification)
    }

    #if DEBUG
        /// Snapshots only: a description proposed for `stopped`, a start proposed on its project, and agents'
        /// time today.
        func simulate(stopped: TimeEntry?) {
            agentLanes = [
                AgentTime.Lane(agent: "Claude Code", worked: 3 * 3600 + 5 * 60, alone: 2 * 3600 + 10 * 60),
                AgentTime.Lane(agent: "Codex", worked: 40 * 60, alone: 25 * 60),
            ]
            guard let stopped else { return }
            let earlier = model.recent.first { !$0.title.isEmpty && $0.id != stopped.id }
            review = DescriptionReview(
                entry: stopped,
                state: .ready(
                    SessionSummary(
                        title: "Retry failed webhooks with backoff",
                        continues: earlier.map { .init(entryId: $0.id, title: $0.title) },
                        sources: [.init(provider: "github", title: "Webhook retries #42")]), by: .onDevice))
            connectors = try? JSONDecoder.ballast.decode(
                [Connector].self, from: Data(#"[{ "id": "github", "name": "GitHub", "connected": true }]"#.utf8))
            preferences.sources = Set(registry.entries.map(\.id))
            let client = model.project(stopped.projectId)?.clientId
            preferences.folders = [
                WorkFolder(path: NSHomeDirectory() + "/Code/acme", target: client.map { .client($0) }),
                WorkFolder(path: NSHomeDirectory() + "/Code/acme/platform-api", target: .project(stopped.projectId)),
            ]
            preferences.rules = [
                AttributionRule(match: .domain, pattern: "acme.atlassian.net", target: .project(stopped.projectId))
            ]
            prompts = [
                ActivityPrompt(
                    proposal: StartProposal(
                        target: client.map { .client($0) }, since: .now.addingTimeInterval(-25 * 60),
                        folder: "acme"),
                    untracked: false)
            ]
        }
    #endif
}

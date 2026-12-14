import ActivityKit
import ActivityStore
import AppKit
import BallastCore
import OSLog
import Observation
import Permissions
import Summarization

private let log = Logger(subsystem: "fr.mathislambert.Ballast", category: "activity")

/// A start the engine proposes, shown in the panel, the palette and a notification until the user answers or
/// the activity stops.
struct ActivityPrompt: Identifiable, Equatable {
    enum Kind { case start, untracked }
    let kind: Kind
    let proposal: StartProposal
    var id: String { kind == .start ? "start" : "untracked" }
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
/// and no session is written but through `AppModel`.
@MainActor @Observable
final class ActivityCenter {
    let registry = SourceRegistry.standard
    private(set) var preferences: ActivityPreferences
    private(set) var prompts: [ActivityPrompt] = []
    private(set) var review: DescriptionReview?
    private(set) var observations: [ObservedActivity] = []
    private(set) var permissions: [Permission: PermissionStatus] = [:]
    private(set) var onDeviceUnavailability: SummarizerUnavailability?
    /// The services connected to the server; nil until read (or signed out).
    private(set) var connectors: [Connector]?
    /// Set by the panel while it shows, so suggestions don't also arrive as notifications.
    var panelVisible = false

    @ObservationIgnored private let model: AppModel
    @ObservationIgnored let store: ActivityStore
    @ObservationIgnored private let notifier = Notifier()
    @ObservationIgnored private let summarizers: Summarizers
    @ObservationIgnored private let server: ServerSummarizer
    /// Why the server can't write descriptions now (signed out, or no model on it).
    private(set) var serverUnavailability: SummarizerUnavailability?
    @ObservationIgnored private var engine: ActivityEngine
    @ObservationIgnored private var tasks: [SourceID: Task<Void, Never>] = [:]
    @ObservationIgnored private var heartbeat: Timer?
    /// Events per source since the observed log was last written.
    @ObservationIgnored private var counts: [SourceID: Int] = [:]
    @ObservationIgnored private var lastLog = Date.now
    @ObservationIgnored private var lastReview = Date.distantPast
    @ObservationIgnored private var lastPurge = Date.distantPast
    @ObservationIgnored private let live: Bool

    /// `live` false (snapshots) reads nothing.
    init(model: AppModel, store: ActivityStore, live: Bool = true) {
        self.model = model
        self.store = store
        self.live = live
        let preferences = ActivityPreferences.load()
        self.preferences = preferences
        if live { preferences.save() }
        engine = ActivityEngine(configuration: preferences.engine)
        server = ServerSummarizer { @MainActor [weak model] in model?.api }
        summarizers = Summarizers(onDevice: OnDeviceSummarizer(), server: server)
        observations = (try? store.observations()) ?? []
        guard live else { return }
        model.sessionEnded = { [weak self] in self?.sessionEnded($0) }
        notifier.answered = { [weak self] id, action in self?.answer(id, action) }
        let heartbeat = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        heartbeat.tolerance = 20
        RunLoop.main.add(heartbeat, forMode: .common)
        self.heartbeat = heartbeat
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
            || next.exclusions != preferences.exclusions || next.isPaused() != preferences.isPaused()
        let added = next.sources.subtracting(preferences.sources)
        preferences = next
        if live { preferences.save() }
        engine.configuration = preferences.engine
        if restart { restartSources() }
        if !added.isEmpty { Task { await askPermissions(for: added) } }
    }

    func isOn(_ source: SourceID) -> Bool { preferences.sources.contains(source) }

    func set(_ source: SourceID, _ on: Bool) {
        update { if on { $0.sources.insert(source) } else { $0.sources.remove(source) } }
    }

    func pause(for duration: TimeInterval?) {
        update { $0.pausedUntil = duration.map { .now.addingTimeInterval($0) } }
        if duration != nil { clearPrompts() }
    }

    /// The first time a source is turned on, macOS asks for what it needs (and for notifications).
    private func askPermissions(for sources: Set<SourceID>) async {
        let needed = sources.compactMap(registry.entry).flatMap(\.permissions).filter {
            if case .automation = $0 { return false }  // per browser, from Settings
            return true
        }
        for permission in needed + [.notifications] where await Permissions.status(permission) == .notDetermined {
            await Permissions.request(permission)
        }
        await refreshPermissions()
    }

    // MARK: Sources

    /// Starts the sources that are on (stopping the others), each in its own task; reads nothing while paused.
    private func restartSources() {
        for task in tasks.values { task.cancel() }
        tasks = [:]
        guard live, !preferences.isPaused() else { return }
        let context = preferences.context
        for entry in registry.entries where preferences.sources.contains(entry.id) {
            let stream = entry.make(context).start()
            tasks[entry.id] = Task { [weak self] in
                for await event in stream {
                    self?.consume(event)
                }
            }
        }
    }

    private func consume(_ event: ActivityEvent) {
        guard !preferences.exclusions.excludes(event) else { return }
        do {
            try store.record([event])
        } catch {
            log.error("recording an event failed")
        }
        counts[event.source, default: 0] += 1
        handle(engine.ingest(event, context: context, now: .now))
    }

    private var context: ActivityEngine.Context {
        .init(
            running: model.running, attribution: preferences.attribution, history: model.recent,
            day: model.workingDay)
    }

    /// Every minute: the rules that depend on time, the end of a pause, then rarer chores.
    private func tick() {
        if let until = preferences.pausedUntil, until <= .now { update { $0.pausedUntil = nil } }
        handle(engine.tick(context: context, now: .now))
        if model.running != nil || engine.span == nil { clearPrompts() }
        if Date.now.timeIntervalSince(lastLog) >= 15 * 60 { writeLog() }
        if Date.now.timeIntervalSince(lastReview) >= 15 * 60 { reviewUncovered() }
        if Date.now.timeIntervalSince(lastPurge) >= 6 * 3600 {
            lastPurge = .now
            try? store.purge(before: .now.addingTimeInterval(-Double(preferences.retentionDays) * 86_400))
        }
    }

    // MARK: Proposals

    private func handle(_ proposals: [Proposal]) {
        for proposal in proposals {
            switch proposal {
            case .start(let start): show(ActivityPrompt(kind: .start, proposal: start))
            case .untracked(let start): show(ActivityPrompt(kind: .untracked, proposal: start))
            case .idle(let entry, let start, let end, let reason):
                let why =
                    switch reason {
                    case .noInput: String(localized: "No input")
                    case .screenLocked: String(localized: "Screen locked")
                    case .asleep: String(localized: "Mac asleep")
                    }
                propose(
                    Suggestion(
                        kind: .idle, key: "idle:\(entry.id):\(Int(start.timeIntervalSince1970))", start: start,
                        end: end, projectId: entry.projectId, title: entry.displayTitle, detail: why))
            case .longTimer(let entry):
                propose(
                    Suggestion(
                        kind: .longTimer, key: "long:\(entry.id):\(model.workingDay.day(of: .now))",
                        start: entry.startedAt, end: .now, projectId: entry.projectId, title: entry.displayTitle,
                        detail: String(
                            localized:
                                "Still running since \(Display.dayAndTime(entry.startedAt, zone: model.timeZone))")
                    ))
            }
        }
    }

    private func propose(_ suggestion: Suggestion) {
        if (try? store.propose(suggestion)) == true { model.reload() }
    }

    private func show(_ prompt: ActivityPrompt) {
        prompts.removeAll { $0.id == prompt.id }
        prompts.append(prompt)
        guard !isOnScreen else { return }
        notifier.post(prompt.id, .start, title: headline(prompt), body: action(prompt))
    }

    private var isOnScreen: Bool { panelVisible || PaletteWindow.shared.isVisible }

    /// The project a prompt starts: its own, else the one a new timer would start on.
    func project(of prompt: ActivityPrompt) -> UUID? { prompt.proposal.projectId ?? model.nextTimerProject }

    /// "Activity in Hybird · Ellie since 14:05", "Working 45 min without a timer".
    func headline(_ prompt: ActivityPrompt) -> String {
        let since = Display.time(prompt.proposal.since, zone: model.timeZone)
        switch prompt.kind {
        case .start:
            return String(localized: "Activity in \(model.label(prompt.proposal.projectId)) since \(since)")
        case .untracked:
            let minutes = Int(Date.now.timeIntervalSince(prompt.proposal.since) / 60)
            return String(localized: "Working \(minutes) min without a timer")
        }
    }

    /// Under the headline: the folder the activity is in, or the project a reminder would start.
    func detail(_ prompt: ActivityPrompt) -> String {
        switch prompt.kind {
        case .start:
            return prompt.proposal.folder.map { String(localized: "In the \($0) folder") }
                ?? model.label(prompt.proposal.projectId)
        case .untracked:
            return project(of: prompt).map(model.label) ?? String(localized: "No project")
        }
    }

    /// A connected service's name ("GitHub" for "github").
    func providerName(_ id: String) -> String {
        let known = ["github": "GitHub", "gitlab": "GitLab", "clickup": "ClickUp"]
        return connectors?.first { $0.id == id }?.name ?? known[id] ?? id.capitalized
    }

    /// "Start from 14:05".
    func action(_ prompt: ActivityPrompt) -> String {
        String(localized: "Start from \(Display.time(prompt.proposal.since, zone: model.timeZone))")
    }

    func accept(_ prompt: ActivityPrompt) {
        guard let projectId = project(of: prompt) else { return }
        clearPrompts()
        model.start(projectId: projectId, at: prompt.proposal.since, announce: !panelVisible)
    }

    func notNow(_ prompt: ActivityPrompt) {
        engine.holdBack(prompt.proposal, untracked: prompt.kind == .untracked, now: .now)
        prompts.removeAll { $0.id == prompt.id }
        notifier.remove(prompt.id)
    }

    private func clearPrompts() {
        for prompt in prompts { notifier.remove(prompt.id) }
        if !prompts.isEmpty { prompts = [] }
    }

    private func answer(_ id: String, _ action: Notifier.Action) {
        if let prompt = prompts.first(where: { $0.id == id }) {
            switch action {
            case .primary: accept(prompt)
            case .dismiss: notNow(prompt)
            case .open: PaletteWindow.shared.show(model: model, activity: self)
            }
        } else if let review, id == Self.describeNotification {
            switch action {
            case .primary:
                if case .ready(let summary, _) = review.state { accept(review, title: summary.title) }
            case .dismiss: skip(review)
            case .open: PaletteWindow.shared.show(model: model, activity: self)
            }
        }
    }

    // MARK: Review: calendar events and commits without a session

    private func reviewUncovered() {
        lastReview = .now
        let window = DateInterval(start: .now.addingTimeInterval(-7 * 86_400), end: .now)
        guard
            let events = try? store.events(in: window, kinds: [.meeting, .commit])
                .filter({ preferences.sources.contains($0.source) }), !events.isEmpty,
            let entries = try? model.store.entries(
                in: DateInterval(start: window.start.addingTimeInterval(-86_400), end: window.end))
        else { return }
        let found = Review.uncovered(events, entries: entries, attribution: preferences.attribution) { title in
            QuickEntry.matchProject(
                title.split(separator: " ").map(String.init), projects: model.activeProjects,
                clients: model.clients, recent: model.recent
            ).0
        }
        var proposed = false
        for work in found {
            let detail =
                work.kind == .commits
                ? String(localized: "\(work.count) commits in \(work.place ?? "")")
                : String(localized: "From your calendar")
            let title = work.title.isEmpty ? String(localized: "Calendar event") : work.title
            let suggestion = Suggestion(
                kind: work.kind, key: work.key, start: work.interval.start, end: work.interval.end,
                projectId: work.projectId, title: title, detail: detail)
            proposed = (try? store.propose(suggestion)) == true || proposed
        }
        if proposed { model.reload() }
    }

    // MARK: Observed log

    /// One line per source that read something since the last line.
    private func writeLog() {
        lastLog = .now
        for (source, count) in counts.sorted(by: { $0.key.rawValue < $1.key.rawValue }) where count > 0 {
            let name = registry.entry(source)?.title ?? source.rawValue
            try? store.observe(ObservedActivity(source: source, summary: String(localized: "\(name): \(count) events")))
        }
        counts = [:]
        observations = (try? store.observations()) ?? []
    }

    /// The last events recorded, for Settings.
    func latestEvents() -> [ActivityEvent] { (try? store.latestEvents(limit: 50)) ?? [] }

    func lastActivity(in folder: WorkFolder) -> Date? { try? store.lastActivity(in: folder) }

    /// Forgets the raw events, the observed log and every suggestion not accepted.
    func clear() {
        try? store.clear()
        counts = [:]
        observations = []
        model.reload()
    }

    // MARK: Settings status

    func refreshPermissions() async {
        var all: [Permission] = [.notifications]
        for entry in registry.entries where preferences.sources.contains(entry.id) {
            all += entry.permissions.filter {
                if case .automation(let bundleID) = $0 { return Permissions.isInstalled(bundleID) }
                return true
            }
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
        engine.timerStopped(projectId: entry.projectId, at: entry.endedAt ?? .now)
        clearPrompts()
        guard preferences.describesOnStop, let end = entry.endedAt, end.timeIntervalSince(entry.startedAt) >= 5 * 60,
            !entry.isBilled
        else { return }
        review = DescriptionReview(entry: entry, state: .writing)
        Task { await describe(entry, until: end) }
    }

    private func describe(_ entry: TimeEntry, until end: Date) async {
        let interval = DateInterval(start: entry.startedAt, end: end)
        let local = (try? store.events(in: interval)) ?? []
        let remote = (try? await model.api?.activityEvents(in: interval, projectId: entry.projectId)) ?? []
        var hints = ThreadHints(local)
        hints.formUnion(
            ThreadHints(
                issues: Set(remote.compactMap { $0.hints.issue?.uppercased() }),
                branches: Set(
                    remote.compactMap { event in
                        event.hints.branch.flatMap { branch in
                            event.hints.repository.map {
                                "\($0.split(separator: "/").last ?? "")@\(branch)".lowercased()
                            }
                        }
                    }),
                repositories: Set(remote.compactMap { $0.hints.repository?.split(separator: "/").last?.lowercased() })))
        let request = SummaryRequest(
            interval: interval, projectId: entry.projectId, entryId: entry.id, project: model.label(entry.projectId),
            language: model.client(ofProject: entry.projectId)?.language ?? Locale.current.language.languageCode?
                .identifier ?? "en",
            local: local.compactMap(TimelineItem.init),
            remote: remote.map {
                TimelineItem(
                    start: $0.at, end: $0.endAt, kind: .connector($0.provider), subject: $0.provider, detail: $0.title,
                    url: $0.url)
            },
            earlier: WorkThread.continued(by: hints, projectId: entry.projectId, among: earlierSessions(before: entry)),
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
                body: "\(summary.title)\n\(Display.duration(interval.duration)) · \(model.label(entry.projectId))")
        }
    }

    /// The last week's described sessions, with what their activity hints at.
    private func earlierSessions(before entry: TimeEntry) -> [EarlierSession] {
        let window = DateInterval(start: entry.startedAt.addingTimeInterval(-7 * 86_400), end: entry.startedAt)
        let entries = ((try? model.store.entries(in: window)) ?? [])
            .filter { $0.id != entry.id && !$0.title.isEmpty && $0.endedAt != nil }
            .suffix(30)
        return entries.map { earlier in
            let events = (try? store.events(in: DateInterval(start: earlier.startedAt, end: earlier.endedAt!))) ?? []
            return EarlierSession(
                entryId: earlier.id, title: earlier.title, projectId: earlier.projectId, end: earlier.endedAt!,
                hints: ThreadHints(events))
        }
    }

    /// Records the description through the model, on the session as it is now.
    func accept(_ review: DescriptionReview, title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        dismissReview()
        guard !title.isEmpty, let current = try? model.store.entry(review.entry.id), current.deletedAt == nil,
            !current.isBilled
        else { return }
        model.rename(current, title)
    }

    /// Opens the session form with the proposal in it.
    func edit(_ review: DescriptionReview) {
        dismissReview()
        guard var current = try? model.store.entry(review.entry.id), current.deletedAt == nil else { return }
        if case .ready(let summary, _) = review.state { current.title = summary.title }
        model.edit(current)
    }

    func skip(_ review: DescriptionReview) { dismissReview() }

    private func dismissReview() {
        review = nil
        notifier.remove(Self.describeNotification)
    }

    #if DEBUG
        /// Snapshots only: a description proposed for `stopped`, and a start proposed on its project.
        func simulate(stopped: TimeEntry?) {
            guard let stopped else { return }
            let earlier = model.recent.first { !$0.title.isEmpty && $0.id != stopped.id }
            review = DescriptionReview(
                entry: stopped,
                state: .ready(
                    SessionSummary(
                        title: "Finished the onboarding flow",
                        continues: earlier.map { .init(entryId: $0.id, title: $0.title) },
                        sources: [.init(provider: "github", title: "Onboarding flow #42")]), by: .onDevice))
            preferences.sources = Set(registry.entries.map(\.id))
            preferences.folders = [WorkFolder(path: NSHomeDirectory() + "/Code/hybird", projectId: stopped.projectId)]
            preferences.rules = [
                AttributionRule(match: .domain, pattern: "hybird.atlassian.net", projectId: stopped.projectId)
            ]
            prompts = [
                ActivityPrompt(
                    kind: .start,
                    proposal: StartProposal(
                        projectId: stopped.projectId, since: .now.addingTimeInterval(-25 * 60), folder: "hybird"))
            ]
        }
    #endif
}

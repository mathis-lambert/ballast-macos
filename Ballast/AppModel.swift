import AppKit
import BallastCore
import Network
import OSLog
import Observation

private let log = Logger(subsystem: "fr.mathislambert.Ballast", category: "app")

/// Owns the local mirror, the sign-in and the sync loop, and every action views take. Views read its
/// properties and call its methods; they never write to the store.
@MainActor @Observable
final class AppModel {
    enum Connection: Equatable {
        case signedOut
        /// The browser is open on the consent screen.
        case signingIn
        case online
        /// The server didn't answer; edits wait in the outbox.
        case offline(since: Date)
        /// The tokens were refused: sign in again. Local data and queued edits are kept.
        case expired
    }

    let store: LocalStore
    private(set) var account: OAuth.Account?
    private(set) var connection: Connection = .signedOut
    private(set) var isSyncing = false
    private(set) var projects: [Project] = []
    private(set) var clients: [Client] = []
    private(set) var running: TimeEntry?
    /// Live sessions of the current week (working days, Monday first).
    private(set) var week: [TimeEntry] = []
    private(set) var recent: [TimeEntry] = []
    /// Any day of the week the calendar window shows.
    var calendarAnchor = Date.now {
        didSet { loadCalendar() }
    }
    /// Sessions overlapping the calendar's week, deleted ones left out.
    private(set) var calendarEntries: [TimeEntry] = []
    private(set) var budgets: [BudgetUsage] = []
    private(set) var unbilled: [Totals.Unbilled] = []
    private(set) var overwritten: [Overwritten] = []
    private(set) var suggestions: [Suggestion] = []
    private(set) var pending = 0
    private(set) var lastSync: Date?
    private(set) var lastError: String?
    var signInError: String?
    /// Ticks every few seconds while a timer runs, for the menu-bar reading and the budget.
    private(set) var now = Date.now

    var timerTitle = ""
    var timerProject: UUID?

    // MARK: Window state (where the main window is, what floats over it)

    /// The main window's sidebar section.
    var section: MainSection = .today
    /// The project the Sessions list is narrowed to.
    var sessionProject: UUID?
    /// The session editor sheet over the main window.
    var editor: EntryEditorRequest?
    /// The command palette over the main window.
    var paletteVisible = false
    /// The last action that can be taken back, shown for a few seconds.
    private(set) var toast: Toast?
    /// Set by a scene view that can open windows; the floating panels have none of their own.
    @ObservationIgnored var openMainWindow: (() -> Void)?

    /// The business time zone. The server does not publish it, so it defaults to this Mac's.
    var timeZone: TimeZone {
        didSet { UserDefaults.standard.set(timeZone.identifier, forKey: "timeZone") }
    }
    var workingDay: WorkingDay { WorkingDay(timeZone: timeZone) }

    @ObservationIgnored let transport: Transport
    @ObservationIgnored private var engine: SyncEngine?
    @ObservationIgnored private var pendingSignIn: OAuth.Pending?
    @ObservationIgnored private var kicked = false
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private let path = NWPathMonitor()
    @ObservationIgnored private var backoff: TimeInterval = 5

    init(store: LocalStore, transport: Transport = URLSessionTransport()) {
        self.store = store
        self.transport = transport
        timeZone = UserDefaults.standard.string(forKey: "timeZone").flatMap(TimeZone.init(identifier:)) ?? .current
        var stored = UserDefaults.standard.data(forKey: "account")
        #if DEBUG
            // Snapshots render the local mirror only: never the account signed in on this Mac.
            if ProcessInfo.processInfo.environment["BALLAST_SNAPSHOT_DIR"] != nil { stored = nil }
        #endif
        if let data = stored,
            let account = try? JSONDecoder().decode(OAuth.Account.self, from: data)
        {
            self.account = account
            if tokenStore(for: account.issuer).load() != nil {
                connect(account)
            } else {
                connection = .expired
            }
        }
        reload()
        startTicker()
        path.pathUpdateHandler = { [weak self] path in
            if path.status == .satisfied { Task { @MainActor in self?.kick() } }
        }
        path.start(queue: .main)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.kick() } }
    }

    // MARK: Derived

    var isSignedIn: Bool { account != nil && connection != .signedOut }
    var isOffline: Bool { if case .offline = connection { true } else { false } }

    func project(_ id: UUID?) -> Project? { projects.first { $0.id == id } }
    func client(_ id: UUID?) -> Client? { clients.first { $0.id == id } }
    func client(ofProject id: UUID?) -> Client? { client(project(id)?.clientId) }
    var activeProjects: [Project] { projects.filter { !$0.archived } }

    /// "Hybird · Agent platform".
    func label(_ projectId: UUID?) -> String {
        [client(ofProject: projectId)?.name, project(projectId)?.name].compactMap { $0 }.joined(separator: " · ")
    }

    /// The project a new timer starts on: the chosen one, else the last one tracked.
    var nextTimerProject: UUID? {
        timerProject ?? recent.first(where: { project($0.projectId)?.archived == false })?.projectId
            ?? activeProjects.first?.id
    }

    var today: [TimeEntry] {
        let interval = workingDay.interval(containing: now)
        return week.filter { interval.contains($0.startedAt) }
    }

    func seconds(_ entries: [TimeEntry]) -> TimeInterval { entries.reduce(0) { $0 + $1.seconds(at: now) } }

    var weekDays: [(day: Date, seconds: TimeInterval)] {
        let days = workingDay.days(ofWeekContaining: now)
        return Array(zip(days, Totals.seconds(byDay: days, entries: week, day: workingDay, now: now)))
    }

    /// The contract of the running session's client (or project), else of the last project tracked.
    var currentBudget: (budget: BudgetUsage, used: TimeInterval)? {
        guard let projectId = running?.projectId ?? nextTimerProject, let project = project(projectId) else {
            return budgets.first.map {
                ($0, Totals.budgetSeconds($0, entries: recentForBudgets, projects: projects, day: workingDay, now: now))
            }
        }
        let budget =
            budgets.first { $0.projectId == projectId }
            ?? budgets.first { $0.clientId == project.clientId && $0.projectId == nil }
        return budget.map {
            ($0, Totals.budgetSeconds($0, entries: recentForBudgets, projects: projects, day: workingDay, now: now))
        }
    }

    /// Live sessions of the last 100 days, oldest first: enough for a quarter's contract and the insights.
    private(set) var history: [TimeEntry] = []
    private var recentForBudgets: [TimeEntry] { history }

    /// Distinct projects tracked lately, most recent first, archived ones left out.
    var recentProjects: [(projectId: UUID, title: String)] {
        var seen = Set<UUID>()
        var result: [(UUID, String)] = []
        for entry in recent where !seen.contains(entry.projectId) && project(entry.projectId)?.archived == false {
            seen.insert(entry.projectId)
            result.append((entry.projectId, entry.title))
        }
        return result
    }

    /// What waits for a decision: suggestions and replaced versions.
    var inboxCount: Int { suggestions.count + overwritten.count }

    /// Seconds tracked on each project since `start`, running session included.
    func seconds(byProject entries: [TimeEntry]) -> [(projectId: UUID, seconds: TimeInterval)] {
        Dictionary(grouping: entries, by: \.projectId)
            .map { ($0.key, seconds($0.value)) }
            .sorted { $0.1 > $1.1 }
    }

    // MARK: Navigation

    /// Brings the main window forward on `section`.
    func show(_ section: MainSection) {
        self.section = section
        openMainWindow?()
        NSApp.activate()
    }

    func showSessions(of projectId: UUID?) {
        sessionProject = projectId
        show(.sessions)
    }

    func edit(_ entry: TimeEntry) { editor = EntryEditorRequest(entry: entry) }

    func showToast(_ message: String, undo: (() -> Void)? = nil) {
        toast = Toast(message: message, undo: undo)
    }
    func clearToast(_ id: UUID) { if toast?.id == id { toast = nil } }

    // MARK: Timer

    func start(projectId: UUID, title: String = "", at: Date = .now) {
        perform { try store.start(projectId: projectId, title: title, at: at) }
        timerTitle = ""
    }

    func stop(at: Date = .now) { perform { try store.stop(at: at) } }

    func toggleTimer() {
        if running != nil {
            stop()
        } else if let project = nextTimerProject {
            start(projectId: project, title: timerTitle)
        }
    }

    /// Stops the running session and starts another at the same instant.
    func switchTo(_ projectId: UUID, title: String = "") { start(projectId: projectId, title: title) }

    func save(_ entry: TimeEntry) { perform { try store.save(entry) } }
    /// Deletes a session; the toast's Undo records it again as a new session.
    func delete(_ entry: TimeEntry) {
        perform { try store.delete(entry.id) }
        showToast(String(localized: "Session deleted")) { [weak self] in
            guard let self else { return }
            self.save(
                TimeEntry(
                    projectId: entry.projectId, title: entry.title, startedAt: entry.startedAt,
                    endedAt: entry.endedAt ?? .now, billable: entry.billable))
        }
    }

    /// Records the same session again, right after it ends (or now, for one running).
    func duplicate(_ entry: TimeEntry) {
        let length = entry.seconds(at: .now)
        let end = min(.now, (entry.endedAt ?? .now).addingTimeInterval(length))
        let start = end.addingTimeInterval(-length)
        save(
            TimeEntry(
                projectId: entry.projectId, title: entry.title, startedAt: start, endedAt: end, billable: entry.billable
            ))
        showToast(String(localized: "Session duplicated"))
    }

    /// Applies a drag in the calendar. Billed and running sessions don't move, and none moves into the future.
    func move(_ entry: TimeEntry, _ move: CalendarMove) {
        guard !entry.isBilled, !entry.isRunning, !move.isNone else { return }
        let moved = move.applied(to: entry, calendar: workingDay.calendar)
        guard let end = moved.endedAt, end <= .now.addingTimeInterval(60) else {
            lastError = String(localized: "A session can’t be in the future.")
            return
        }
        save(moved)
    }

    // MARK: Calendar

    var calendarWeek: DateInterval { workingDay.week(containing: calendarAnchor) }
    var calendarDays: [DateInterval] {
        workingDay.days(ofWeekContaining: calendarAnchor).map { workingDay.interval(containing: $0) }
    }
    func showCalendarWeek(_ offset: Int) {
        if offset == 0 {
            calendarAnchor = .now
        } else if let next = workingDay.calendar.date(byAdding: .day, value: 7 * offset, to: calendarAnchor) {
            calendarAnchor = next
        }
    }
    private func loadCalendar() {
        let week = calendarWeek
        calendarEntries = (try? store.entries(in: week)) ?? []
    }

    func rename(_ entry: TimeEntry, _ title: String) {
        var entry = entry
        entry.title = title
        save(entry)
    }

    /// Records the line typed in the quick-entry field. Returns nil, or why it could not.
    @discardableResult
    func quickEntry(_ text: String) -> String? {
        let parsed = parseQuick(text)
        guard let projectId = parsed.projectId else { return String(localized: "Name a project or a client.") }
        if let interval = parsed.interval {
            guard interval.end <= .now.addingTimeInterval(60) else {
                return String(localized: "A session can’t be in the future.")
            }
            save(TimeEntry(projectId: projectId, title: parsed.title, startedAt: interval.start, endedAt: interval.end))
        } else {
            start(projectId: projectId, title: parsed.title)
        }
        return nil
    }

    func parseQuick(_ text: String) -> QuickEntry {
        QuickEntry.parse(text, projects: projects, clients: clients, recent: recent, now: .now, day: workingDay)
    }

    // MARK: Replaced versions

    func restore(_ record: Overwritten) { perform { try store.restore(record) } }
    func dismiss(_ record: Overwritten) { perform { try store.dismiss(record) } }

    // MARK: Suggestions (accepted ones become sessions)

    func accept(_ suggestion: Suggestion, projectId: UUID) {
        perform {
            try store.save(
                TimeEntry(
                    projectId: projectId, title: suggestion.title, startedAt: suggestion.start, endedAt: suggestion.end)
            )
            try store.settle(suggestion.id, as: .accepted)
        }
    }

    func dismiss(_ suggestion: Suggestion) { perform { try store.settle(suggestion.id, as: .dismissed) } }

    /// An idle stretch while the timer ran: keep it, take it out (the session ends when it began and a new one
    /// starts when it ended), or stop the timer when it began.
    enum IdleChoice { case keep, remove, stopAtIdle }
    func resolveIdle(_ suggestion: Suggestion, _ choice: IdleChoice) {
        perform {
            try store.settle(suggestion.id, as: choice == .keep ? .dismissed : .accepted)
            guard choice != .keep, let running = try store.running(), running.startedAt < suggestion.start else {
                return
            }
            var ended = running
            ended.endedAt = suggestion.start
            try store.save(ended)
            if choice == .remove {
                try store.start(projectId: running.projectId, title: running.title, at: suggestion.end)
            }
        }
    }

    func propose(_ suggestion: Suggestion) {
        if (try? store.propose(suggestion)) == true { reload() }
    }

    private func perform(_ edit: () throws -> Void) {
        do {
            try edit()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            log.error("local edit failed: \(String(describing: type(of: error)), privacy: .public)")
        }
        reload()
        kick()
    }

    // MARK: Reading the mirror

    func reload() {
        do {
            projects = try store.projects()
            clients = try store.clients()
            running = try store.running()
            week = try store.entries(in: workingDay.week(containing: .now))
            history = try store.entries(
                in: DateInterval(start: .now.addingTimeInterval(-100 * 86_400), end: .now.addingTimeInterval(86_400)))
            recent = Array(history.reversed().prefix(50))
            loadCalendar()
            budgets = store.meta("budgets") ?? []
            unbilled = Totals.unbilled(entries: try store.allLiveEntries(), projects: projects)
            overwritten = try store.overwritten()
            suggestions = try store.pendingSuggestions()
            pending = try store.pendingCount()
            lastSync = store.meta("lastSync")
        } catch {
            log.error("reading the mirror failed")
        }
        now = .now
    }

    /// Moves the clock the views read; the calendar calls it once a minute while it is open.
    func tick() { now = .now }

    #if DEBUG
        /// Snapshots only: shows the signed-in interface over the local mirror, without a server.
        func simulateSignedIn() {
            guard account == nil, let server = URL(string: "https://ballast.example.com") else { return }
            account = OAuth.Account(
                issuer: server, server: server, clientId: "snapshot",
                metadata: OAuth.Metadata(
                    issuer: server.absoluteString, authorizationEndpoint: "", tokenEndpoint: "",
                    registrationEndpoint: ""))
            connection = .online
        }
    #endif

    private func startTicker() {
        ticker = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.running != nil { self.now = .now }
            }
        }
    }

    // MARK: Sign in with Ballast

    func signIn(_ text: String) async {
        signInError = nil
        guard let server = OAuth.serverURL(from: text) else {
            signInError = String(localized: "Enter your Ballast address, like ballast.example.com.")
            return
        }
        connection = .signingIn
        do {
            let metadata = try await OAuth.discover(server, transport: transport)
            guard let issuer = URL(string: metadata.issuer) else { throw OAuth.Failure.notBallast }
            if pendingSignIn?.account.issuer == issuer {
                // The last attempt never came back: the consent page may have refused a registration the server
                // has since cleaned up (it forgets those that never got a token). Register again.
                forgetClientId(for: issuer)
            }
            let account = OAuth.Account(
                issuer: issuer, server: server, clientId: try await clientId(for: issuer, metadata), metadata: metadata)
            let pending = OAuth.begin(account)
            pendingSignIn = pending
            #if DEBUG
                // Tests drive the consent screen in another browser: hand them the URL instead.
                if let file = ProcessInfo.processInfo.environment["BALLAST_AUTH_URL_FILE"] {
                    try pending.url.absoluteString.write(toFile: file, atomically: true, encoding: .utf8)
                    return
                }
            #endif
            NSWorkspace.shared.open(pending.url)
        } catch {
            connection = account == nil ? .signedOut : .expired
            signInError = Self.describe(error)
        }
    }

    func cancelSignIn() {
        pendingSignIn = nil
        connection = account == nil ? .signedOut : .expired
    }

    /// A registration is per server and reused; the server forgets those that never got a token.
    private func clientId(for issuer: URL, _ metadata: OAuth.Metadata) async throws -> String {
        var known = UserDefaults.standard.dictionary(forKey: "clientIds") as? [String: String] ?? [:]
        if let id = known[issuer.absoluteString] { return id }
        let id = try await OAuth.register(metadata, transport: transport)
        known[issuer.absoluteString] = id
        UserDefaults.standard.set(known, forKey: "clientIds")
        return id
    }

    private func forgetClientId(for issuer: URL) {
        var known = UserDefaults.standard.dictionary(forKey: "clientIds") as? [String: String] ?? [:]
        known[issuer.absoluteString] = nil
        UserDefaults.standard.set(known, forKey: "clientIds")
    }

    /// `ballast://oauth/callback?…` from the browser, or `ballast://connect?server=…` from a link.
    func handle(_ url: URL) {
        guard url.scheme == "ballast" else { return }
        log.info("link received: \(url.host ?? "", privacy: .public)")
        switch url.host {
        case "oauth": Task { await completeSignIn(url) }
        case "connect":
            NSApp.activate()
            Task { await signIn(url.absoluteString) }
        default: break
        }
    }

    private func completeSignIn(_ url: URL) async {
        guard let pending = pendingSignIn else {
            log.info("sign-in answer without a request in progress")
            return
        }
        pendingSignIn = nil
        do {
            let tokens = try await OAuth.complete(pending, callback: url, transport: transport)
            let account = pending.account
            if store.meta("issuer", as: URL.self) != account.issuer {
                // Another server: what is mirrored belongs to the previous one.
                try store.reset()
                try store.setMeta("issuer", account.issuer)
            }
            tokenStore(for: account.issuer).save(tokens)
            UserDefaults.standard.set(try JSONEncoder().encode(account), forKey: "account")
            self.account = account
            connect(account)
            NSApp.activate()
        } catch {
            log.error("sign-in failed: \(String(describing: error), privacy: .public)")
            connection = account == nil ? .signedOut : .expired
            signInError = Self.describe(error)
        }
    }

    func signOut() async {
        guard let account else { return }
        let tokens = tokenStore(for: account.issuer)
        if let current = tokens.load() { await OAuth.revoke(account, current, transport: transport) }
        tokens.save(nil)
        engine = nil
        loop?.cancel()
        loop = nil
        self.account = nil
        UserDefaults.standard.removeObject(forKey: "account")
        connection = .signedOut
    }

    private func connect(_ account: OAuth.Account) {
        let auth = AuthSession(
            account: account, store: tokenStore(for: account.issuer), transport: transport,
            onSignedOut: { [weak self] in Task { @MainActor in self?.connection = .expired } })
        engine = SyncEngine(store: store, api: BallastAPI(base: account.server, auth: auth, transport: transport))
        connection = .online
        loop?.cancel()
        loop = Task { [weak self] in await self?.runLoop() }
    }

    // MARK: Sync loop

    /// Asks the loop to sync now (after an edit, when the network returns, on wake).
    func kick() { kicked = true }

    private func runLoop() async {
        while !Task.isCancelled {
            await syncOnce()
            // Waiting writes are retried soon, with backoff while offline; otherwise poll the feed every minute.
            let interval: TimeInterval = isOffline ? backoff : pending > 0 ? 3 : 60
            var waited: TimeInterval = 0
            kicked = false
            while waited < interval && !kicked && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                waited += 0.5
            }
            if connection == .expired || connection == .signedOut { return }
        }
    }

    func syncNow() async {
        await syncOnce()
    }

    private func syncOnce() async {
        guard let engine, !isSyncing, connection != .expired else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            try await engine.sync()
            connection = .online
            backoff = 5
            lastError = nil
        } catch let error as APIError {
            switch error {
            case .offline, .unavailable:
                if case .offline = connection {} else { connection = .offline(since: .now) }
                backoff = min(backoff * 2, 60)
            case .signedOut:
                connection = .expired
            default:
                lastError = Self.describe(error)
            }
        } catch {
            lastError = Self.describe(error)
        }
        reload()
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case OAuth.Failure.notBallast: String(localized: "No Ballast server answers at this address.")
        case OAuth.Failure.denied(let reason) where !reason.isEmpty: reason
        case OAuth.Failure.denied: String(localized: "The sign-in was declined.")
        case OAuth.Failure.stateMismatch, OAuth.Failure.wrongIssuer:
            String(localized: "This sign-in answer doesn’t match the request. Try again.")
        case OAuth.Failure.registrationRefused(let reason), OAuth.Failure.tokenRefused(let reason):
            reason.isEmpty ? String(localized: "The server refused the sign-in. Try again.") : reason
        case APIError.offline: String(localized: "The server can’t be reached.")
        case APIError.rejected(_, let message) where !message.isEmpty: message
        default: String(localized: "Something went wrong. Try again.")
        }
    }

    // MARK: Web

    func openWeb(_ path: String = "") {
        guard let account else { return }
        NSWorkspace.shared.open(account.server.appending(path: path))
    }
}

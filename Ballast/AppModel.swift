import ActivityKit
import ActivityStore
import AppKit
import BallastCore
import Network
import OSLog
import Observation

private let log = Logger(subsystem: "fr.mathislambert.Ballast", category: "app")

/// Asks a loop for one more turn: a request made while it is busy is kept for its next wait.
@MainActor
private final class Kicks {
    private var asked = false
    private var sleep: Task<Void, Never>?

    func send() {
        asked = true
        sleep?.cancel()
    }

    /// Returns when asked, after `seconds`, or when the caller's task is cancelled.
    func wait(upTo seconds: TimeInterval) async {
        if !asked {
            let sleep = Task { _ = try? await Task.sleep(for: .seconds(seconds)) }
            self.sleep = sleep
            await withTaskCancellationHandler {
                await sleep.value
            } onCancel: {
                sleep.cancel()
            }
        }
        asked = false
    }
}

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
    /// Suggestions to review: proposed by `ActivityCenter` through `propose`, settled here.
    let activityStore: ActivityStore
    private(set) var account: OAuth.Account?
    /// The signed-in server's API.
    @ObservationIgnored private(set) var api: BallastAPI?
    var connection: Connection { isSigningIn ? .signingIn : link }
    /// The browser is open on the consent screen. What the server says goes on underneath, so cancelling goes back
    /// to it.
    private var isSigningIn = false
    private var link: Connection = .signedOut
    private(set) var projects: [Project] = []
    private(set) var clients: [Client] = []
    private(set) var running: TimeEntry?
    /// Live sessions of the current week (working days, Monday first).
    private(set) var week: [TimeEntry] = []
    private(set) var recent: [TimeEntry] = []
    private(set) var overwritten: [Overwritten] = []
    private(set) var suggestions: [Suggestion] = []
    /// Drafts to review and finished months to prepare, from the statements the server last gave.
    private(set) var billing: [BillingTodo] = []
    private(set) var pending = 0
    private(set) var lastSync: Date?
    /// The account and its access, as the server last described it (nil from a server without `GET /account`).
    private(set) var accountInfo: AccountInfo?
    /// The workspace is read-only (its plan ended): edits are kept here and sent once access is back.
    private(set) var writesPaused = false
    var signInError: String?
    /// Ticks every few seconds while a timer runs, for the menu-bar reading.
    private(set) var now = Date.now

    var timerTitle = ""
    var timerProject: UUID?

    /// How the menu-bar item reads while a timer runs.
    var menuBarStyle: MenuBarStyle {
        didSet { UserDefaults.standard.set(menuBarStyle.rawValue, forKey: "menuBarStyle") }
    }
    /// What the interface shows on the model's behalf: the HUD and the session editor (set by the app).
    @ObservationIgnored var present = Presenter()
    /// A session this Mac stopped (or switched away from), with its end.
    @ObservationIgnored var sessionEnded: (TimeEntry) -> Void = { _ in }

    /// The business time zone. The server does not publish it, so it defaults to this Mac's.
    var timeZone: TimeZone {
        didSet { UserDefaults.standard.set(timeZone.identifier, forKey: "timeZone") }
    }
    var workingDay: WorkingDay { WorkingDay(timeZone: timeZone) }

    @ObservationIgnored let transport: Transport
    @ObservationIgnored private var engine: SyncEngine?
    @ObservationIgnored private var pendingSignIn: OAuth.Pending?
    @ObservationIgnored private var kicks = Kicks()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private let path = NWPathMonitor()
    @ObservationIgnored private var backoff: TimeInterval = 5
    /// The last round sent or settled something: more may follow at once.
    @ObservationIgnored private var madeProgress = false

    /// The hosted Ballast. Another server (development, testing) is chosen at sign-in.
    static let defaultServer = URL(string: "https://app.getballast.fr")!

    init(store: LocalStore, activityStore: ActivityStore, transport: Transport = URLSessionTransport()) {
        self.store = store
        self.activityStore = activityStore
        self.transport = transport
        timeZone = UserDefaults.standard.string(forKey: "timeZone").flatMap(TimeZone.init(identifier:)) ?? .current
        menuBarStyle = UserDefaults.standard.string(forKey: "menuBarStyle").flatMap(MenuBarStyle.init) ?? .time
        var stored = UserDefaults.standard.data(forKey: "account")
        #if DEBUG
            // Snapshots render the local mirror only: never the account signed in on this Mac.
            if ProcessInfo.processInfo.environment["BALLAST_SNAPSHOT_DIR"] != nil { stored = nil }
        #endif
        if let data = stored,
            let account = try? JSONDecoder().decode(OAuth.Account.self, from: data)
        {
            self.account = account
            do {
                if try tokenStore(for: account.issuer).load() != nil { connect(account) } else { link = .expired }
            } catch {
                // The Keychain is locked: syncing asks it again until it opens.
                connect(account)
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
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.retryWrites() } }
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

    /// "Hybird" for a whole client, "Hybird · Agent platform" for a project; one no longer known says so.
    func label(_ target: Target?) -> String {
        switch target {
        case .client(let id): client(id)?.name ?? String(localized: "Unknown client")
        case .project(let id): project(id) == nil ? String(localized: "Unknown project") : label(id)
        case nil: ""
        }
    }

    /// A project's client. Projects are never removed from the mirror (archived ones stay), so this misses only
    /// one not read yet: the store is asked again before giving up.
    func clientId(ofProject id: UUID) -> UUID? {
        project(id)?.clientId ?? (try? store.projects())?.first { $0.id == id }?.clientId
    }

    /// What the activity rules read to turn a client into a project.
    var catalog: ProjectCatalog { ProjectCatalog(projects: projects, clients: clients, recent: recent) }

    /// The active projects by client, clients and projects by name: the menus that list projects share it.
    var projectsByClient: [(client: Client, projects: [Project])] {
        let byClient = Dictionary(grouping: activeProjects, by: \.clientId)
        return clients.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }.compactMap {
            client in
            guard let projects = byClient[client.id] else { return nil }
            return (client, projects.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
        }
    }

    /// The project a new timer starts on: the chosen one, else the last one tracked. Never an archived one: the
    /// server refuses its sessions.
    var nextTimerProject: UUID? {
        activeProjects.first { $0.id == timerProject }?.id
            ?? recentProjects.first
            ?? activeProjects.first?.id
    }

    var today: [TimeEntry] {
        let interval = workingDay.interval(containing: now)
        return week.filter { interval.contains($0.startedAt) }
    }

    func seconds(_ entries: [TimeEntry]) -> TimeInterval { entries.reduce(0) { $0 + $1.seconds(at: now) } }

    /// This week's total, running session included.
    var weekSeconds: TimeInterval { seconds(week) }

    /// Distinct projects tracked lately, most recent first, archived ones left out.
    var recentProjects: [UUID] {
        var seen = Set<UUID>()
        return recent.compactMap { entry in
            guard project(entry.projectId)?.archived == false, seen.insert(entry.projectId).inserted else {
                return nil
            }
            return entry.projectId
        }
    }

    /// The last finished sessions worth continuing: one per project and description, most recent first.
    var resumable: [TimeEntry] {
        var seen = Set<String>()
        return recent.filter { entry in
            !entry.isRunning && project(entry.projectId)?.archived == false
                && seen.insert("\(entry.projectId)|\(entry.title.lowercased())").inserted
        }
    }

    /// What waits for a decision: suggestions and replaced versions.
    var inboxCount: Int { suggestions.count + overwritten.count }

    /// A session as one line: its description, or the project's name when it has none.
    func lineTitle(_ entry: TimeEntry) -> String {
        entry.title.isEmpty ? project(entry.projectId)?.name ?? "" : entry.title
    }
    /// Under `lineTitle`: the client and project, or the client alone when the project is the title.
    func lineSubtitle(_ entry: TimeEntry) -> String {
        entry.title.isEmpty ? client(ofProject: entry.projectId)?.name ?? "" : label(entry.projectId)
    }

    /// Why a session from `start` to `end` (nil: running) can't be recorded, or nil.
    func problem(start: Date, end: Date?) -> String? {
        if let end, end <= start { return String(localized: "The end must come after the start.") }
        if (end ?? start) > .now.addingTimeInterval(60) {
            return String(localized: "A session can’t be in the future.")
        }
        return nil
    }

    // MARK: Presenting

    func edit(_ entry: TimeEntry, title: String? = nil) {
        present.editor(EntryEditorRequest(entry: entry, title: title))
    }
    func newSession() { present.editor(EntryEditorRequest()) }
    func showToast(
        _ message: String, detail: String? = nil, symbol: String = "checkmark.circle.fill", undo: (() -> Void)? = nil
    ) {
        present.toast(Toast(message: message, detail: detail, symbol: symbol, undo: undo))
    }

    // MARK: Timer

    /// Starts a timer (stopping the running one at the same instant). `announce` confirms it in the HUD, for
    /// shortcuts and the palette, which leave nothing else on screen.
    func start(projectId: UUID, title: String = "", at: Date = .now, announce: Bool = false) {
        let done = perform { try store.start(projectId: projectId, title: title, at: at) }
        timerTitle = ""
        if announce && done {
            showToast(
                String(localized: "Timer started"),
                detail: [title, label(projectId)].filter { !$0.isEmpty }.joined(separator: " · "),
                symbol: "play.circle.fill")
        }
    }

    func stop(at: Date = .now, announce: Bool = false) {
        let stopped = running
        let done = perform { try store.stop(at: at) }
        if announce, done, let stopped {
            showToast(
                String(localized: "Timer stopped"),
                detail: "\(Display.duration(stopped.seconds(at: at))) · \(label(stopped.projectId))",
                symbol: "stop.circle.fill")
        }
    }

    func toggleTimer(announce: Bool = false) {
        if running != nil {
            stop(announce: announce)
        } else if let project = nextTimerProject {
            start(projectId: project, title: timerTitle, announce: announce)
        }
    }

    /// A new session, billable as its project is.
    private func newEntry(_ projectId: UUID, title: String, start: Date, end: Date) -> TimeEntry {
        TimeEntry(
            projectId: projectId, title: title, startedAt: start, endedAt: end,
            billable: project(projectId)?.billable ?? true)
    }

    /// The session as it is stored now; nil once deleted.
    func current(_ entry: TimeEntry) -> TimeEntry? {
        (try? store.entry(entry.id)).flatMap { $0.deletedAt == nil ? $0 : nil }
    }

    @discardableResult
    func save(_ entry: TimeEntry) -> Bool { perform { try store.save(entry) } }

    /// Saves a session from a form or a typed line; `announce` confirms it in the HUD.
    func record(_ entry: TimeEntry, isNew: Bool = true, suggestion: Suggestion? = nil, announce: Bool = false) {
        let done = suggestion.map { accept($0, as: entry) } ?? save(entry)
        if announce && done {
            showToast(
                isNew ? String(localized: "Session added") : String(localized: "Session saved"),
                detail: "\(Display.duration(entry.seconds(at: .now))) · \(label(entry.projectId))")
        }
    }
    /// Deletes a session; the toast's Undo records it again as a new session.
    func delete(_ entry: TimeEntry) {
        guard perform({ try store.delete(entry.id) }) else { return }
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
        let copy = TimeEntry(
            projectId: entry.projectId, title: entry.title, startedAt: start, endedAt: end, billable: entry.billable)
        if save(copy) { showToast(String(localized: "Session duplicated")) }
    }

    func rename(_ entry: TimeEntry, _ title: String) {
        var entry = entry
        entry.title = title
        save(entry)
    }

    /// Records the line typed in the palette. Returns nil, or why it could not.
    @discardableResult
    func quickEntry(_ text: String, announce: Bool = false) -> String? {
        let parsed = parseQuick(text)
        guard let projectId = parsed.projectId else { return String(localized: "Name a project or a client.") }
        if let interval = parsed.interval {
            if let problem = problem(start: interval.start, end: interval.end) { return problem }
            record(
                newEntry(projectId, title: parsed.title, start: interval.start, end: interval.end),
                announce: announce)
        } else {
            start(projectId: projectId, title: parsed.title, announce: announce)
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
        accept(
            suggestion,
            as: newEntry(projectId, title: suggestion.title, start: suggestion.start, end: suggestion.end))
    }

    /// Records the suggestion as `entry`, edited or not.
    @discardableResult
    func accept(_ suggestion: Suggestion, as entry: TimeEntry) -> Bool {
        perform {
            try store.save(entry)
            try activityStore.settle(suggestion.id, as: .accepted)
        }
    }

    func dismiss(_ suggestion: Suggestion) { perform { try activityStore.settle(suggestion.id, as: .dismissed) } }

    /// Adds what activity proposes, unless the same was proposed before; reloads when something was new.
    func propose(_ suggestions: [Suggestion]) {
        guard !suggestions.isEmpty else { return }
        do {
            if try activityStore.propose(suggestions) > 0 { reload() }
        } catch {
            log.error("proposing suggestions failed")
        }
    }

    /// Makes the uncovered work waiting for review what `found` says (`ActivityStore.reviewed`).
    func reviewed(_ found: [Suggestion], sources: Set<SourceID>, since start: Date) {
        do {
            if try activityStore.reviewed(found, sources: sources, since: start) { reload() }
        } catch {
            log.error("reviewing suggestions failed")
        }
    }

    /// Forgets the raw activity, the observed log and the suggestions not accepted.
    func clearActivity() {
        do {
            try activityStore.clear()
        } catch {
            log.error("clearing activity failed")
        }
        reload()
    }

    /// An idle stretch while the timer ran: keep it, take it out (the session ends when it began and a new one
    /// starts when it ended), or stop the timer when it began.
    enum IdleChoice { case keep, remove, stopAtIdle }
    func resolveIdle(_ suggestion: Suggestion, _ choice: IdleChoice) {
        perform {
            if choice != .keep { try store.takeOut(suggestion.interval, resume: choice == .remove) }
            try activityStore.settle(suggestion.id, as: choice == .keep ? .dismissed : .accepted)
        }
    }

    /// Writes the agent sessions ActivityCenter worked out from this Mac's activity (`AgentTime.reconcile`), like
    /// any edit: through the store, then synced.
    func recordAgentTime(save: [TimeEntry], delete: [TimeEntry]) {
        guard isSignedIn, !save.isEmpty || !delete.isEmpty else { return }
        perform { try store.recordAgentTime(save: save, delete: delete) }
    }

    /// Runs a local edit, then reloads and syncs; a session that no longer runs is reported (`sessionEnded`),
    /// whatever ended it. False when the edit failed (the HUD says so).
    @discardableResult
    private func perform(_ edit: () throws -> Void) -> Bool {
        let before = running
        defer { kick() }
        do {
            try edit()
        } catch {
            log.error("local edit failed: \(String(describing: type(of: error)), privacy: .public)")
            reload()
            showToast(String(localized: "The change couldn’t be saved."), symbol: "exclamationmark.triangle.fill")
            return false
        }
        reload()
        if let before, before.id != running?.id, let ended = current(before), ended.endedAt != nil {
            sessionEnded(ended)
        }
        return true
    }

    // MARK: Reading the mirror

    func reload() {
        do {
            update(\.projects, try store.projects())
            update(\.clients, try store.clients())
            update(\.running, try store.running())
            update(\.week, try store.entries(in: workingDay.week(containing: .now)))
            update(\.recent, try store.recentEntries(limit: 50))
            update(\.overwritten, try store.overwritten())
            update(\.suggestions, try activityStore.pendingSuggestions())
            update(
                \.billing,
                BillingTodo.list(
                    statements: try store.statements(), unbilled: try store.unbilled(),
                    today: workingDay.day(of: .now)))
            update(\.pending, try store.pendingCount())
            update(\.lastSync, store.meta("lastSync"))
            update(\.accountInfo, store.meta("accountInfo", as: AccountInfo.self))
        } catch {
            log.error("reading the mirror failed")
        }
        now = .now
    }

    /// Assigns only what changed, so a sync that brings nothing doesn't redraw every view.
    private func update<Value: Equatable>(_ key: ReferenceWritableKeyPath<AppModel, Value>, _ value: Value) {
        if self[keyPath: key] != value { self[keyPath: key] = value }
    }

    #if DEBUG
        /// Snapshots only: shows the signed-in interface over the local mirror, without a server.
        func simulateSignedIn() {
            guard account == nil else { return }
            let server = Self.defaultServer
            account = OAuth.Account(
                issuer: server, server: server, clientId: "snapshot",
                metadata: OAuth.Metadata(
                    issuer: server.absoluteString, authorizationEndpoint: "", tokenEndpoint: "",
                    registrationEndpoint: ""))
            link = .online
        }
    #endif

    private func startTicker() {
        let ticker = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.running != nil { self.now = .now }
            }
        }
        ticker.tolerance = 1
        // Common modes: the menu-bar reading keeps moving while a menu or the panel is open.
        RunLoop.main.add(ticker, forMode: .common)
        self.ticker = ticker
    }

    // MARK: Sign in with Ballast

    /// Signs in to the hosted Ballast, or to the server already signed in to (sign in again).
    func signIn() async {
        await signIn((account?.server ?? Self.defaultServer).absoluteString)
    }

    func signIn(_ text: String) async {
        signInError = nil
        guard let server = OAuth.serverURL(from: text) else {
            signInError = String(localized: "Enter your Ballast address, like ballast.example.com.")
            return
        }
        isSigningIn = true
        do {
            let metadata = try await OAuth.discover(server, transport: transport)
            guard let issuer = URL(string: metadata.issuer) else { throw OAuth.Failure.notBallast }
            if pendingSignIn?.account.issuer == issuer {
                // The last attempt never came back: the consent page may have refused a registration the server
                // has since cleaned up (it forgets those that never got a token). Register again.
                forgetClientId(for: issuer)
            }
            let account = OAuth.Account(
                issuer: issuer, server: OAuth.apiServer(server, issuer: issuer),
                clientId: try await clientId(for: issuer, metadata), metadata: metadata)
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
            isSigningIn = false
            signInError = Self.describe(error)
        }
    }

    func cancelSignIn() {
        pendingSignIn = nil
        isSigningIn = false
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
            await stopSyncing()
            if store.meta("issuer", as: URL.self) != account.issuer {
                // Another server: what is mirrored belongs to the previous one. Edits not sent yet stay queued.
                try store.resetMirror()
                try store.setMeta("issuer", account.issuer)
            }
            tokenStore(for: account.issuer).save(tokens)
            UserDefaults.standard.set(try JSONEncoder().encode(account), forKey: "account")
            self.account = account
            connect(account)
            NSApp.activate()
        } catch {
            log.error("sign-in failed: \(String(describing: error), privacy: .public)")
            isSigningIn = false
            signInError = Self.describe(error)
            // Stopped for the new sign-in, which failed: the previous one goes on.
            if engine == nil, let account { connect(account) }
        }
    }

    func signOut() async {
        guard let account else { return }
        let store = tokenStore(for: account.issuer)
        let tokens = try? store.load()
        store.save(nil)
        self.account = nil
        api = nil
        UserDefaults.standard.removeObject(forKey: "account")
        link = .signedOut
        await stopSyncing()
        if self.account == nil {
            writesPaused = false
            try? self.store.setMeta("accountInfo", AccountInfo?.none)
            reload()
        }
        if let tokens { await OAuth.revoke(account, tokens, transport: transport) }
    }

    private func connect(_ account: OAuth.Account) {
        let auth = AuthSession(
            account: account, store: tokenStore(for: account.issuer), transport: transport,
            onSignedOut: { [weak self] in Task { @MainActor in if self?.account != nil { self?.link = .expired } } })
        let api = BallastAPI(base: account.server, auth: auth, transport: transport)
        self.api = api
        let engine = SyncEngine(store: store, api: api)
        self.engine = engine
        isSigningIn = false
        link = .online
        backoff = 5
        let previous = loop
        previous?.cancel()
        let kicks = Kicks()
        self.kicks = kicks
        loop = Task { [weak self] in
            await previous?.value
            await self?.runLoop(engine, kicks)
        }
    }

    /// Ends the loop and waits for its round to stop: nothing it still held is written after that.
    private func stopSyncing() async {
        engine = nil
        loop?.cancel()
        await loop?.value
    }

    // MARK: Sync loop

    /// Asks the loop to sync now (after an edit, when the network returns, on wake).
    func kick() { kicks.send() }

    /// Tries the writes a read-only workspace held back, now rather than at the next half-hour retry (the app
    /// became active, the panel opened).
    func retryWrites() {
        guard writesPaused, let engine else { return }
        Task {
            await engine.retryWrites()
            kick()
        }
    }

    private func runLoop(_ engine: SyncEngine, _ kicks: Kicks) async {
        while !Task.isCancelled {
            await syncOnce(engine)
            if Task.isCancelled || link == .expired || link == .signedOut { return }
            // Waiting writes are retried soon while they go through, with backoff while offline; otherwise (writes
            // paused or held back) poll the feed every minute. A read-only workspace retries its writes every half
            // hour, in the engine.
            await kicks.wait(upTo: isOffline ? backoff : pending > 0 && madeProgress && !writesPaused ? 3 : 60)
        }
    }

    private func syncOnce(_ engine: SyncEngine) async {
        madeProgress = false
        do {
            let report = try await engine.sync()
            guard !Task.isCancelled else { return }
            link = .online
            backoff = 5
            madeProgress = report.sent + report.conflicts > 0
            writesPaused = report.writesPaused
        } catch {
            // Signed out or in again: this round says nothing about the server connected now.
            guard !Task.isCancelled else { return }
            switch error {
            case APIError.offline, APIError.unavailable:
                if case .offline = link {} else { link = .offline(since: .now) }
                backoff = min(backoff * 2, 60)
            case APIError.signedOut:
                link = .expired
            default:
                log.error("sync failed: \(String(describing: type(of: error)), privacy: .public)")
            }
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
        case APIError.planRequired:
            String(localized: "Your Ballast access ended: sessions are kept on this Mac and sent once it’s back.")
        case APIError.rejected(_, let message) where !message.isEmpty: message
        default: String(localized: "Something went wrong. Try again.")
        }
    }

    // MARK: Web

    /// The statement on the web: the draft to review, or a new one for the client's month.
    func open(_ todo: BillingTodo) {
        switch todo {
        case .review(let statement): openWeb("statements/\(statement.id.uuidString.lowercased())")
        case .prepare(let client, _, let month, _):
            // Without a month (time over several months), the web picks the period.
            openWeb(
                "statements/new",
                query: [URLQueryItem(name: "client", value: client.uuidString.lowercased())]
                    + (month.map { [URLQueryItem(name: "month", value: $0)] } ?? []))
        }
    }

    /// The account's settings on the web, where access is renewed.
    func openAccountSettings() { openWeb("settings", query: [URLQueryItem(name: "tab", value: "account")]) }

    func openWeb(_ path: String = "", query: [URLQueryItem] = []) {
        guard let account,
            var components = URLComponents(
                url: account.server.appending(path: path), resolvingAgainstBaseURL: false)
        else { return }
        if !query.isEmpty { components.queryItems = query }
        if let url = components.url { NSWorkspace.shared.open(url) }
    }
}

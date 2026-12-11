import AppKit
import BallastCore
import EventKit
import Observation

/// Suggestions from activity. Every source is off until the user turns it on, each on its own. What a source
/// reads stays on this Mac; only a suggestion the user accepts becomes a session on the server. Never
/// screenshots, keystrokes, window titles or browsing history: idle detection reads only how long ago the last
/// input happened, the lock and sleep notifications; the calendar source reads event times and titles; the
/// commit source reads commit times and subjects in the folders the user lists.
@MainActor @Observable
final class ActivityCenter {
    struct Repository: Codable, Hashable, Identifiable {
        var path: String
        var projectId: UUID?
        var id: String { path }
        var name: String { URL(fileURLWithPath: path).lastPathComponent }
    }

    private let model: AppModel
    private let defaults = UserDefaults.standard

    private(set) var enabled: Set<ActivitySource>
    var idleMinutes: Int { didSet { defaults.set(idleMinutes, forKey: "activity.idleMinutes") } }
    private(set) var repositories: [Repository]
    private(set) var calendarAccess: EKAuthorizationStatus = EKEventStore.authorizationStatus(for: .event)
    private(set) var observations: [ObservedActivity] = []

    @ObservationIgnored private let events = EKEventStore()
    @ObservationIgnored private var poll: Timer?
    @ObservationIgnored private var idleSince: Date?
    @ObservationIgnored private var awaySince: (start: Date, reason: String)?
    @ObservationIgnored private var lastScan: Date = .distantPast

    init(model: AppModel) {
        self.model = model
        enabled = Set(
            (defaults.stringArray(forKey: "activity.enabled") ?? []).compactMap(ActivitySource.init(rawValue:)))
        idleMinutes = max(2, defaults.integer(forKey: "activity.idleMinutes").nonZero ?? 10)
        repositories =
            defaults.data(forKey: "activity.repositories").flatMap {
                try? JSONDecoder().decode([Repository].self, from: $0)
            } ?? []
        observations = (try? model.store.observations()) ?? []

        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.away(String(localized: "Mac asleep")) }
        }
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.back() }
        }
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) {
            [weak self] _ in
            Task { @MainActor in self?.away(String(localized: "Screen locked")) }
        }
        distributed.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) {
            [weak self] _ in
            Task { @MainActor in self?.back() }
        }
        poll = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    // MARK: Settings

    func isOn(_ source: ActivitySource) -> Bool { enabled.contains(source) }

    func set(_ source: ActivitySource, _ on: Bool) {
        if on { enabled.insert(source) } else { enabled.remove(source) }
        defaults.set(enabled.map(\.rawValue).sorted(), forKey: "activity.enabled")
        if on && source == .calendar { Task { await requestCalendar() } }
        if on { scanSoon(force: true) }
    }

    func addRepository(_ url: URL) {
        guard !repositories.contains(where: { $0.path == url.path }) else { return }
        repositories.append(Repository(path: url.path, projectId: nil))
        saveRepositories()
    }

    func link(_ repository: Repository, to projectId: UUID?) {
        guard let index = repositories.firstIndex(of: repository) else { return }
        repositories[index].projectId = projectId
        saveRepositories()
    }

    func remove(_ repository: Repository) {
        repositories.removeAll { $0 == repository }
        saveRepositories()
    }

    private func saveRepositories() {
        defaults.set(try? JSONEncoder().encode(repositories), forKey: "activity.repositories")
    }

    /// Forgets the observed log and every suggestion not accepted.
    func clear() {
        try? model.store.clearActivity()
        observations = []
        model.reload()
    }

    private func requestCalendar() async {
        _ = try? await events.requestFullAccessToEvents()
        calendarAccess = EKEventStore.authorizationStatus(for: .event)
        scanSoon(force: true)
    }

    // MARK: Idle, lock and sleep

    private func tick() {
        guard let running = model.running else {
            idleSince = nil
            return
        }
        if isOn(.idle) {
            let anyInput = CGEventType(rawValue: ~0)!
            let quiet = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
            let threshold = TimeInterval(idleMinutes * 60)
            if quiet >= threshold, idleSince == nil {
                idleSince = Date.now.addingTimeInterval(-quiet)
            } else if quiet < 30, let start = idleSince {
                idleSince = nil
                proposeIdle(
                    running, from: start, to: Date.now.addingTimeInterval(-quiet), reason: String(localized: "No input")
                )
            }
        }
        if isOn(.longTimer), Detect.isUnusuallyLong(running, history: model.recent, day: model.workingDay) {
            let key = "long:\(running.id):\(model.workingDay.day(of: .now))"
            let suggestion = Suggestion(
                source: .longTimer, key: key, start: running.startedAt, end: .now, projectId: running.projectId,
                title: running.displayTitle,
                detail: String(
                    localized: "Still running since \(Display.dayAndTime(running.startedAt, zone: model.timeZone))"))
            if (try? model.store.propose(suggestion)) == true {
                note(.longTimer, String(localized: "A timer ran unusually long"))
                model.reload()
            }
        }
        if Date.now.timeIntervalSince(lastScan) > 15 * 60 { scanSoon() }
    }

    private func away(_ reason: String) {
        guard isOn(.idle), model.running != nil, awaySince == nil else { return }
        awaySince = (Date.now, reason)
    }

    private func back() {
        defer { awaySince = nil }
        guard let away = awaySince, let running = model.running else { return }
        proposeIdle(running, from: away.start, to: .now, reason: away.reason)
    }

    private func proposeIdle(_ running: TimeEntry, from start: Date, to end: Date, reason: String) {
        guard end.timeIntervalSince(start) >= TimeInterval(idleMinutes * 60), start > running.startedAt else { return }
        let suggestion = Suggestion(
            source: .idle, key: "idle:\(running.id):\(Int(start.timeIntervalSince1970))", start: start, end: end,
            projectId: running.projectId, title: running.displayTitle, detail: reason)
        if (try? model.store.propose(suggestion)) == true {
            note(
                .idle,
                String(localized: "\(reason) for \(Display.duration(end.timeIntervalSince(start))) while the timer ran")
            )
            model.reload()
        }
    }

    // MARK: Work without a timer

    func scanSoon(force: Bool = false) {
        guard force || Date.now.timeIntervalSince(lastScan) > 10 * 60 else { return }
        lastScan = .now
        Task {
            if isOn(.calendar) { scanCalendar() }
            if isOn(.commits) { await scanCommits() }
            model.reload()
        }
    }

    private var window: DateInterval { DateInterval(start: .now.addingTimeInterval(-7 * 86_400), end: .now) }

    private func covered() -> [TimeEntry] {
        (try? model.store.entries(in: DateInterval(start: window.start.addingTimeInterval(-86_400), end: window.end)))
            ?? []
    }

    private func scanCalendar() {
        calendarAccess = EKEventStore.authorizationStatus(for: .event)
        guard calendarAccess == .fullAccess else { return }
        let predicate = events.predicateForEvents(withStart: window.start, end: window.end, calendars: nil)
        let found = events.events(matching: predicate).filter {
            !$0.isAllDay && $0.endDate.timeIntervalSince($0.startDate) >= 15 * 60 && $0.endDate <= .now
        }
        let entries = covered()
        var proposed = 0
        for event in found {
            let title = event.title?.trimmingCharacters(in: .whitespaces) ?? ""
            let guess = QuickEntry.matchProject(
                title.split(separator: " ").map(String.init), projects: model.activeProjects, clients: model.clients,
                recent: model.recent
            ).0
            for gap in Detect.uncovered(DateInterval(start: event.startDate, end: event.endDate), by: entries) {
                let suggestion = Suggestion(
                    source: .calendar,
                    key: "cal:\(event.calendarItemIdentifier):\(Int(gap.start.timeIntervalSince1970))",
                    start: gap.start, end: gap.end, projectId: guess,
                    title: title.isEmpty ? String(localized: "Calendar event") : title,
                    detail: String(localized: "From your calendar"))
                if (try? model.store.propose(suggestion)) == true { proposed += 1 }
            }
        }
        note(.calendar, String(localized: "Read \(found.count) events of the last 7 days, \(proposed) new suggestions"))
    }

    private func scanCommits() async {
        let entries = covered()
        let since = window.start
        for repository in repositories {
            let commits = await Self.commits(in: repository.path, since: since)
            var proposed = 0
            for session in Detect.sessions(from: commits) {
                for gap in Detect.uncovered(session.interval, by: entries) {
                    let first = session.commits.first!
                    let last = session.commits.last!
                    let suggestion = Suggestion(
                        source: .commits, key: "git:\(first.hash)…\(last.hash):\(Int(gap.start.timeIntervalSince1970))",
                        start: gap.start, end: gap.end, projectId: repository.projectId,
                        title: first.subject,
                        detail: String(localized: "\(session.commits.count) commits in \(repository.name)"))
                    if (try? model.store.propose(suggestion)) == true { proposed += 1 }
                }
            }
            note(
                .commits,
                String(
                    localized:
                        "\(repository.name): \(commits.count) commits of the last 7 days, \(proposed) new suggestions"))
        }
    }

    /// Your commits (by the repository's `user.email`) since `since`: hash, time and subject only.
    nonisolated static func commits(in path: String, since: Date) async -> [Detect.Commit] {
        await Task.detached {
            let email = run(["-C", path, "config", "user.email"]).trimmingCharacters(in: .whitespacesAndNewlines)
            var arguments = [
                "-C", path, "log", "--all", "--no-merges", "--since=\(Int(since.timeIntervalSince1970))",
                "--format=%H%x1f%ct%x1f%s",
            ]
            if !email.isEmpty { arguments.append("--author=\(email)") }
            return run(arguments).split(separator: "\n").compactMap { line -> Detect.Commit? in
                let parts = line.split(separator: "\u{1f}", maxSplits: 2, omittingEmptySubsequences: false)
                guard parts.count == 3, let seconds = TimeInterval(parts[1]) else { return nil }
                return Detect.Commit(
                    hash: String(parts[0]), date: Date(timeIntervalSince1970: seconds), subject: String(parts[2]))
            }
        }.value
    }

    nonisolated private static func run(_ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private func note(_ source: ActivitySource, _ summary: String) {
        try? model.store.observe(ObservedActivity(source: source, summary: summary))
        observations = (try? model.store.observations()) ?? []
    }
}

extension Int {
    fileprivate var nonZero: Int? { self == 0 ? nil : self }
}

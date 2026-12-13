import AppKit
import BallastCore
import KeyboardShortcuts
import Observation

extension KeyboardShortcuts.Name {
    /// Opens the palette from any app. (Stored as "quickEntry", its first name, so a recorded key survives.)
    static let palette = Self("quickEntry", initial: .init(.space, modifiers: [.control, .option]))
    /// Starts the last project, or stops the running timer, from any app.
    static let toggleTimer = Self("toggleTimer", initial: .init(.t, modifiers: [.control, .option]))
    /// Opens the palette on a new session.
    static let newSession = Self("newSession")
    /// Continues the last finished session.
    static let resumeLast = Self("resumeLast")

    /// Starts (or stops) one project.
    static func project(_ id: UUID) -> Self { Self("project-\(id.uuidString)") }
}

enum ShortcutText {
    static func of(_ name: KeyboardShortcuts.Name) -> String {
        KeyboardShortcuts.getShortcut(for: name)?.description ?? ""
    }
    static var palette: String { of(.palette) }
    static var toggleTimer: String { of(.toggleTimer) }
}

/// The global shortcuts, Raycast's way: a few fixed ones, plus one per project the user picks. Every shortcut
/// that acts without showing a window confirms in the HUD.
@MainActor @Observable
final class Hotkeys {
    /// Projects with a shortcut of their own, in the order they were added.
    private(set) var projects: [UUID]
    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private var registered = Set<UUID>()
    /// Snapshots draw the settings without touching this Mac's shortcuts or preferences.
    @ObservationIgnored private let live: Bool

    init(model: AppModel) {
        self.model = model
        #if DEBUG
            live = ProcessInfo.processInfo.environment["BALLAST_SNAPSHOT_DIR"] == nil
        #else
            live = true
        #endif
        projects =
            live ? (UserDefaults.standard.stringArray(forKey: "projectHotkeys") ?? []).compactMap(UUID.init) : []
        guard live else { return }
        // KeyboardShortcuts keeps every handler it is given: register each name once.
        KeyboardShortcuts.onKeyUp(for: .palette) { PaletteWindow.shared.toggle(model: model) }
        KeyboardShortcuts.onKeyUp(for: .toggleTimer) { [weak self] in self?.toggleTimer() }
        KeyboardShortcuts.onKeyUp(for: .newSession) { model.newSession() }
        KeyboardShortcuts.onKeyUp(for: .resumeLast) { [weak self] in self?.resumeLast() }
        projects.forEach(register)
    }

    func add(_ projectId: UUID) {
        guard !projects.contains(projectId) else { return }
        projects.append(projectId)
        register(projectId)
        save()
    }

    func remove(_ projectId: UUID) {
        if live { KeyboardShortcuts.reset(.project(projectId)) }
        projects.removeAll { $0 == projectId }
        save()
    }

    private func register(_ projectId: UUID) {
        guard live, registered.insert(projectId).inserted else { return }
        KeyboardShortcuts.onKeyUp(for: .project(projectId)) { [weak self] in self?.toggle(projectId) }
    }

    private func save() {
        guard live else { return }
        UserDefaults.standard.set(projects.map(\.uuidString), forKey: "projectHotkeys")
    }

    // MARK: Actions with a HUD

    func toggleTimer() {
        if let running = model.running {
            stop(running)
        } else if let project = model.nextTimerProject {
            model.start(projectId: project, title: model.timerTitle)
            started(project)
        }
    }

    /// A project's shortcut: stops it when it runs, else starts it (switching from whatever runs).
    func toggle(_ projectId: UUID) {
        guard model.project(projectId)?.archived == false else { return }
        if let running = model.running, running.projectId == projectId {
            stop(running)
        } else {
            model.switchTo(projectId)
            started(projectId)
        }
    }

    func resumeLast() {
        guard let last = model.resumable.first else { return }
        model.start(projectId: last.projectId, title: last.title)
        started(last.projectId, title: last.title)
    }

    private func stop(_ running: TimeEntry) {
        let length = running.seconds(at: .now)
        model.stop()
        model.showToast(
            String(localized: "Timer stopped"),
            detail: "\(Display.duration(length)) · \(model.label(running.projectId))", symbol: "stop.circle.fill")
    }

    private func started(_ projectId: UUID, title: String = "") {
        model.showToast(
            String(localized: "Timer started"),
            detail: [title, model.label(projectId)].filter { !$0.isEmpty }.joined(separator: " · "),
            symbol: "play.circle.fill")
    }
}

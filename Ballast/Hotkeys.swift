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

/// The global shortcuts, Raycast's way: a few fixed ones, plus one per project the user picks. Shortcuts that act
/// without showing a window confirm in the HUD (the model's `announce`).
@MainActor @Observable
final class Hotkeys {
    /// Projects with a shortcut of their own, in the order they were added.
    private(set) var projects: [UUID]
    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private let defaults: UserDefaults
    /// False draws the settings without registering anything with the system.
    @ObservationIgnored private let live: Bool
    @ObservationIgnored private var registered = Set<UUID>()

    init(model: AppModel, activity: ActivityCenter, defaults: UserDefaults = .standard, live: Bool = true) {
        self.model = model
        self.defaults = defaults
        self.live = live
        projects = (defaults.stringArray(forKey: "projectHotkeys") ?? []).compactMap(UUID.init)
        guard live else { return }
        // KeyboardShortcuts keeps every handler it is given: register each name once.
        KeyboardShortcuts.onKeyUp(for: .palette) { PaletteWindow.shared.toggle(model: model, activity: activity) }
        KeyboardShortcuts.onKeyUp(for: .toggleTimer) { model.toggleTimer(announce: true) }
        KeyboardShortcuts.onKeyUp(for: .newSession) { model.newSession() }
        KeyboardShortcuts.onKeyUp(for: .resumeLast) {
            if let last = model.resumable.first {
                model.start(projectId: last.projectId, title: last.title, announce: true)
            }
        }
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

    private func save() { defaults.set(projects.map(\.uuidString), forKey: "projectHotkeys") }

    /// A project's shortcut: stops it when it runs, else starts it (switching from whatever runs).
    private func toggle(_ projectId: UUID) {
        guard model.project(projectId)?.archived == false else { return }
        if model.running?.projectId == projectId {
            model.stop(announce: true)
        } else {
            model.start(projectId: projectId, announce: true)
        }
    }
}

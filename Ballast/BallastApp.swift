import AppKit
import BallastCore
import KeyboardShortcuts
import SwiftUI

@main
struct BallastApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: AppModel
    @State private var activity: ActivityCenter
    @State private var updater = AppUpdater()

    init() {
        let path = ProcessInfo.processInfo.environment["BALLAST_DATABASE"] ?? (try? LocalStore.defaultPath())
        let store = (try? LocalStore(path: path)) ?? (try! LocalStore())
        let model = AppModel(store: store)
        _model = State(initialValue: model)
        let activity = ActivityCenter(model: model)
        _activity = State(initialValue: activity)
        AppDelegate.model = model
        // Registered once: KeyboardShortcuts keeps every handler it is given.
        KeyboardShortcuts.onKeyUp(for: .toggleTimer) { model.toggleTimer() }
        KeyboardShortcuts.onKeyUp(for: .quickEntry) { QuickEntryWindow.shared.toggle(model: model) }
        #if DEBUG
            Snapshot.startIfRequested(model: model, activity: activity)
        #endif
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarPanel(model: model, activity: activity)
                .tint(Theme.accent)
                .task { updater.start() }
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Window("Calendar", id: "calendar") {
            CalendarView(model: model)
                .tint(Theme.accent)
                .frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 1040, height: 720)
        .windowToolbarStyle(.unified)

        Settings {
            SettingsView(model: model, activity: activity, updater: updater).tint(Theme.accent)
        }
    }
}

/// The menu-bar item: the running project's colour and elapsed time, or the mark at rest.
struct MenuBarLabel: View {
    let model: AppModel
    var body: some View {
        if let running = model.running {
            HStack(spacing: 4) {
                Image(systemName: model.isOffline ? "record.circle.fill" : "record.circle")
                Text(Display.clock(running.seconds(at: model.now))).monospacedDigit()
            }
            .accessibilityLabel("Timer running, \(Display.duration(running.seconds(at: model.now)))")
        } else {
            Image(systemName: model.isOffline ? "clock.badge.exclamationmark" : "clock")
                .accessibilityLabel("Ballast")
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var model: AppModel?

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { Self.model?.handle(url) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

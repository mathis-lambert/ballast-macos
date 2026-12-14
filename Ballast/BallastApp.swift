import ActivityStore
import AppKit
import BallastCore
import SwiftUI

@main
struct BallastApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: AppModel
    @State private var activity: ActivityCenter
    @State private var hotkeys: Hotkeys
    @State private var updater = AppUpdater()

    init() {
        let path = ProcessInfo.processInfo.environment["BALLAST_DATABASE"] ?? (try? LocalStore.defaultPath())
        let store = (try? LocalStore(path: path)) ?? (try! LocalStore())
        // The same database: activity's tables migrate after the mirror's.
        let model = AppModel(store: store, activityStore: try! ActivityStore(store))
        _model = State(initialValue: model)
        var snapshot = false
        #if DEBUG
            // Snapshot runs leave this Mac's global shortcuts and activity to the app that is running.
            snapshot = ProcessInfo.processInfo.environment["BALLAST_SNAPSHOT_DIR"] != nil
        #endif
        let activity = ActivityCenter(model: model, store: model.activityStore, live: !snapshot)
        _activity = State(initialValue: activity)
        PaletteWindow.shared.configure(model: model, activity: activity)
        model.present = Presenter(
            toast: { HUDWindow.shared.show($0) }, editor: { PaletteWindow.shared.show(editor: $0) })
        _hotkeys = State(initialValue: Hotkeys(model: model, live: !snapshot))
        AppDelegate.model = model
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
            MenuBarLabel(reading: MenuBarReading(model))
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(model: model, activity: activity, hotkeys: hotkeys, updater: updater).tint(Theme.accent)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var model: AppModel?

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { Self.model?.handle(url) }
    }
}

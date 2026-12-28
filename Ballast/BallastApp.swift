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
    @State private var updater: AppUpdater

    init() {
        let path = ProcessInfo.processInfo.environment["BALLAST_DATABASE"] ?? (try? LocalStore.defaultPath())
        let (store, activityStore) = Self.openDatabase(path)
        let model = AppModel(store: store, activityStore: activityStore)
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
        let updater = AppUpdater()
        _updater = State(initialValue: updater)
        AppDelegate.app = (model, activity, updater)
        #if DEBUG
            Snapshot.startIfRequested(model: model, activity: activity)
        #endif
    }

    /// Opens the database, or says why it can't be: the app never runs on data it would lose at quit. A damaged
    /// file is set aside, never deleted, when the user asks for a new one.
    private static func openDatabase(_ path: String?) -> (LocalStore, ActivityStore) {
        while true {
            do {
                let path = try path ?? LocalStore.defaultPath()
                let store = try LocalStore(path: path)
                // The same database: activity's tables migrate after the mirror's.
                return (store, try ActivityStore(store))
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .critical
                alert.messageText = String(localized: "Ballast can’t open its data on this Mac")
                alert.informativeText = String(
                    localized:
                        "\(error.localizedDescription)\n\nCheck that the disk isn’t full, then try again. Starting afresh reads your sessions from the server again; the current file is kept beside the new one, with any change not sent yet."
                )
                alert.addButton(withTitle: String(localized: "Try again"))
                alert.addButton(withTitle: String(localized: "Quit Ballast"))
                alert.addButton(withTitle: String(localized: "Start afresh"))
                NSApplication.shared.activate()
                switch alert.runModal() {
                case .alertFirstButtonReturn: continue
                case .alertThirdButtonReturn: setAside(path)
                default: exit(0)
                }
            }
        }
    }

    private static func setAside(_ path: String?) {
        guard let path = path ?? (try? LocalStore.defaultPath()) else { return }
        let stamp = Int(Date.now.timeIntervalSince1970)
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.moveItem(atPath: path + suffix, toPath: "\(path).\(stamp)\(suffix)")
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarPanel(model: model, activity: activity)
                .tint(Theme.accent)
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
    static var app: (model: AppModel, activity: ActivityCenter, updater: AppUpdater)?

    func applicationDidFinishLaunching(_ notification: Notification) { Self.app?.updater.start() }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { Self.app?.model.handle(url) }
    }

    /// Quits once the activity read so far is stored, or after three seconds.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let activity = Self.app?.activity else { return .terminateNow }
        Self.app = nil
        var answered = false
        let answer = {
            if !answered { sender.reply(toApplicationShouldTerminate: true) }
            answered = true
        }
        Task {
            await activity.finish()
            answer()
        }
        Task {
            try? await Task.sleep(for: .seconds(3))
            answer()
        }
        return .terminateLater
    }
}

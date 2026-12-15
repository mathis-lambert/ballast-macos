#if DEBUG
    import ActivityKit
    import ActivityStore
    import AppKit
    import BallastCore
    import SwiftUI

    /// Debug builds only: with `BALLAST_SNAPSHOT_DIR` set, renders the menu-bar panel, the palette (its list,
    /// a typed session, the actions of a line, the session form), the HUD and the shortcut settings in
    /// offscreen windows (light and dark) to PNG files there, so the interface can be checked without capturing
    /// the screen. `BALLAST_SNAPSHOT_SIGNED_IN=1` shows the signed-in interface over the local mirror without a
    /// server.
    @MainActor
    enum Snapshot {
        static func startIfRequested(model: AppModel, activity: ActivityCenter) {
            let environment = ProcessInfo.processInfo.environment
            guard let dir = environment["BALLAST_SNAPSHOT_DIR"] else { return }
            if environment["BALLAST_SNAPSHOT_SIGNED_IN"] == "1" { model.simulateSignedIn() }
            Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { _ in
                Task { @MainActor in
                    // Shortcut settings over throwaway defaults: nothing reaches this Mac's preferences.
                    let suite = "fr.mathislambert.Ballast.snapshot"
                    let defaults = UserDefaults(suiteName: suite)!
                    let hotkeys = Hotkeys(model: model, defaults: defaults, live: false)
                    if let first = model.recentProjects.first { hotkeys.add(first) }
                    defer { defaults.removePersistentDomain(forName: suite) }
                    for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                        render(
                            MenuBarPanel(model: model, activity: activity), appearance: appearance,
                            to: "\(dir)/panel-\(name).png")
                        let list = PaletteController(model: model, activity: activity)
                        render(PaletteWindow.content(list), appearance: appearance, to: "\(dir)/palette-\(name).png")
                        let typed = PaletteController(model: model, activity: activity)
                        typed.query = String(
                            localized: "1h30 review Acme", comment: "A session typed in the palette, in snapshots.")
                        render(
                            PaletteWindow.content(typed), appearance: appearance,
                            to: "\(dir)/palette-typed-\(name).png")
                        let actions = PaletteController(model: model, activity: activity)
                        actions.highlighted = model.running == nil ? 0 : 1 + model.inboxCount
                        actions.actionsOpen = true
                        render(
                            PaletteWindow.content(actions), appearance: appearance,
                            to: "\(dir)/palette-actions-\(name).png")
                        let editor = PaletteController(
                            model: model, activity: activity, editor: EntryEditorRequest(entry: model.resumable.first))
                        render(
                            PaletteWindow.content(editor), appearance: appearance,
                            to: "\(dir)/palette-editor-\(name).png")
                        render(
                            HUDView(
                                toast: Toast(
                                    message: String(localized: "Timer started"), detail: "Hybird · Agent platform",
                                    symbol: "play.circle.fill"), undo: {}),
                            appearance: appearance, to: "\(dir)/hud-\(name).png")
                        // Sign-in and what the panel says when the account is signed out or read-only.
                        render(
                            VStack(spacing: 12) {
                                SignInView(model: model)
                                ExpiredNotice(model: model)
                                ReadOnlyNotice(model: model)
                            }
                            .padding(14).frame(width: 300),
                            appearance: appearance, to: "\(dir)/notices-\(name).png")
                        render(
                            ShortcutSettings(model: model, hotkeys: hotkeys),
                            appearance: appearance, to: "\(dir)/settings-\(name).png",
                            size: NSSize(width: 560, height: 640))
                    }
                    // The idle panel: a copy of the mirror with the timer stopped, so this one stays as it is.
                    if let source = environment["BALLAST_DATABASE"] {
                        let copy = "\(dir)/idle.sqlite"
                        for suffix in ["", "-wal", "-shm"] {
                            try? FileManager.default.removeItem(atPath: copy + suffix)
                            try? FileManager.default.copyItem(atPath: source + suffix, toPath: copy + suffix)
                        }
                        if let store = try? LocalStore(path: copy), let activityStore = try? ActivityStore(store) {
                            let idle = AppModel(store: store, activityStore: activityStore)
                            idle.simulateSignedIn()
                            let stopped = idle.running
                            idle.stop()
                            // What the activity proposes once the timer stopped: a description, then a start.
                            let proposals = ActivityCenter(model: idle, store: activityStore, live: false)
                            proposals.simulate(stopped: stopped.flatMap { try? store.entry($0.id) })
                            let palette = PaletteController(model: idle, activity: proposals)
                            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                                render(
                                    MenuBarPanel(model: idle, activity: proposals), appearance: appearance,
                                    to: "\(dir)/panel-idle-\(name).png")
                                render(
                                    PaletteWindow.content(palette), appearance: appearance,
                                    to: "\(dir)/palette-proposals-\(name).png")
                                render(
                                    ActivitySettings(model: idle, activity: proposals),
                                    appearance: appearance, to: "\(dir)/settings-activity-\(name).png",
                                    size: NSSize(width: 560, height: 1700))
                                render(
                                    SuggestionSettings(model: idle, activity: proposals),
                                    appearance: appearance, to: "\(dir)/settings-suggestions-\(name).png",
                                    size: NSSize(width: 560, height: 900))
                            }
                        }
                    }
                    FileManager.default.createFile(atPath: "\(dir)/done", contents: nil)
                }
            }
        }

        static func render(
            _ view: some View, appearance: NSAppearance.Name, to path: String, size fixed: NSSize? = nil
        ) {
            let host = NSHostingView(
                rootView: view.tint(Theme.accent).background(Color(nsColor: .windowBackgroundColor)))
            host.appearance = NSAppearance(named: appearance)
            host.safeAreaRegions = []
            let size = fixed ?? host.fittingSize
            if let fixed, host.fittingSize.width > fixed.width + 0.5 {
                FileHandle.standardError.write(
                    Data("overflow: \(path) needs \(Int(host.fittingSize.width)) pt, has \(Int(fixed.width))\n".utf8))
            }
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(
                contentRect: NSRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
                styleMask: .borderless,
                backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            window.orderFrontRegardless()
            host.layoutSubtreeIfNeeded()
            // Let lists and charts lay out before drawing.
            RunLoop.current.run(until: .now.addingTimeInterval(0.3))
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
                host.cacheDisplay(in: host.bounds, to: rep)
            }
            window.orderOut(nil)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }
#endif

#if DEBUG
    import AppKit
    import SwiftUI

    /// Debug builds only: with `BALLAST_SNAPSHOT_DIR` set, renders the menu-bar panel, each place of the main
    /// window, the command palette and the session editor in offscreen windows (light and dark) to PNG files
    /// there, so the interface can be checked without capturing the screen. `BALLAST_SNAPSHOT_SIGNED_IN=1`
    /// shows the signed-in interface over the local mirror without a server.
    @MainActor
    enum Snapshot {
        static func startIfRequested(model: AppModel, activity: ActivityCenter) {
            let environment = ProcessInfo.processInfo.environment
            guard let dir = environment["BALLAST_SNAPSHOT_DIR"] else { return }
            if environment["BALLAST_SNAPSHOT_SIGNED_IN"] == "1" { model.simulateSignedIn() }
            // Show the inspector, the widest state of the Sessions page.
            SessionsView.inspectorAtFirst = true
            Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { _ in
                Task { @MainActor in
                    let window = NSSize(width: 1240, height: 800)
                    for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                        render(
                            MenuBarPanel(model: model, activity: activity), appearance: appearance,
                            to: "\(dir)/panel-\(name).png")
                        for section in MainSection.allCases {
                            model.section = section
                            render(
                                MainWindow(model: model, activity: activity), appearance: appearance,
                                to: "\(dir)/\(section.rawValue)-\(name).png", size: window)
                        }
                        // The narrowest window: nothing may need more room than it has.
                        for section in MainSection.allCases {
                            model.section = section
                            render(
                                MainWindow(model: model, activity: activity), appearance: appearance,
                                to: "\(dir)/\(section.rawValue)-narrow-\(name).png",
                                size: NSSize(width: 900, height: 560))
                        }
                        model.section = .today
                        render(
                            CommandPalette(model: model, close: {}).glass(.panel, radius: 18).padding(30),
                            appearance: appearance, to: "\(dir)/palette-\(name).png")
                        render(
                            EntryEditor(model: model, request: EntryEditorRequest(entry: model.calendarEntries.last)),
                            appearance: appearance, to: "\(dir)/editor-\(name).png")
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

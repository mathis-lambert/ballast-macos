#if DEBUG
    import AppKit
    import SwiftUI

    /// Debug builds only: with `BALLAST_SNAPSHOT_DIR` set, renders the menu-bar panel in an offscreen window
    /// every few seconds (light and dark) to PNG files there, so the interface can be checked without capturing
    /// the screen.
    @MainActor
    enum Snapshot {
        static func startIfRequested(model: AppModel, activity: ActivityCenter) {
            guard let dir = ProcessInfo.processInfo.environment["BALLAST_SNAPSHOT_DIR"] else { return }
            Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { _ in
                Task { @MainActor in
                    for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                        render(
                            MenuBarPanel(model: model, activity: activity), appearance: appearance,
                            to: "\(dir)/panel-\(name).png")
                        render(
                            CalendarView(model: model), appearance: appearance, to: "\(dir)/calendar-\(name).png",
                            size: NSSize(width: 1040, height: 640))
                        render(
                            EntryEditor(model: model, request: EntryEditorRequest(entry: model.calendarEntries.last)),
                            appearance: appearance, to: "\(dir)/editor-\(name).png")
                    }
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
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(
                contentRect: NSRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
                styleMask: .borderless,
                backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            window.orderFrontRegardless()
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

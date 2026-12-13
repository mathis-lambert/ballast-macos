import AppKit
import BallastCore
import SwiftUI

/// The palette in a panel over every app, like Raycast: ⌃⌥Space from anywhere, Escape or a click elsewhere
/// closes it. Each opening starts fresh: empty query, focus in the field.
@MainActor
final class PaletteWindow {
    static let shared = PaletteWindow()
    private var panel: NSPanel?
    private var monitor: Any?
    private var controller: PaletteController?
    private static let radius: CGFloat = 18

    var isVisible: Bool { panel?.isVisible == true }

    func toggle(model: AppModel) {
        if isVisible { close() } else { show(model: model) }
    }

    /// Opens on the list, or straight on the session form.
    func show(model: AppModel, editor: EntryEditorRequest? = nil) {
        if isVisible, editor == nil { return }
        let panel = panel ?? make()
        self.panel = panel
        let controller = PaletteController(model: model, editor: editor)
        controller.close = { [weak self] in self?.close() }
        self.controller = controller
        let host = NSHostingView(rootView: Self.content(controller))
        host.sizingOptions = [.preferredContentSize]
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(
                NSPoint(
                    x: frame.midX - panel.frame.width / 2, y: frame.maxY - frame.height * 0.2 - panel.frame.height))
        }
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        listen()
    }

    func close() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        panel?.orderOut(nil)
        // Drop the view so its timers and observers go with it.
        panel?.contentView = nil
        controller = nil
    }

    /// The palette's keys go to the controller before the text field sees them.
    private func listen() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, event.window === panel, let controller = self.controller else {
                return event
            }
            return controller.handle(event) ? nil : event
        }
    }

    private func make() -> NSPanel {
        let panel = PalettePanel(
            contentRect: NSRect(x: 0, y: 0, width: CommandPalette.width, height: CommandPalette.height),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isOpaque = false
        panel.onResign = { [weak self] in
            // A click in another app closes it; a popover of its own (the project list, a date) does not.
            guard let self, let panel = self.panel, panel.isVisible else { return }
            let key = NSApp.keyWindow
            let ownPopover = key.map { $0 !== panel && $0.className.contains("Popover") } ?? false
            if !NSApp.isActive || (key != nil && key !== panel && !ownPopover) { self.close() }
        }
        return panel
    }

    static func content(_ controller: PaletteController) -> some View {
        CommandPalette(palette: controller)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .glass(.panel, radius: radius)
            .lightRing(Theme.accent, radius: radius)
            .panelShadow()
            .padding(24)
            .tint(Theme.accent)
    }
}

private final class PalettePanel: NSPanel {
    var onResign: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override func resignKey() {
        super.resignKey()
        // Let the new key window settle first.
        DispatchQueue.main.async { [weak self] in self?.onResign() }
    }
}

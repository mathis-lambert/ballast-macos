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
    /// Room around the palette for its ring; the shadow is the window's own.

    private var model: AppModel?
    private var activity: ActivityCenter?

    var isVisible: Bool { panel?.isVisible == true }

    /// What every palette shows: set once, at launch.
    func configure(model: AppModel, activity: ActivityCenter) {
        self.model = model
        self.activity = activity
    }

    func toggle() {
        if isVisible { close() } else { show() }
    }

    /// Opens on the list, or straight on the session form.
    func show(editor: EntryEditorRequest? = nil) {
        guard let model, let activity, !isVisible || editor != nil else { return }
        let panel = panel ?? make()
        self.panel = panel
        let controller = PaletteController(model: model, activity: activity, editor: editor)
        controller.close = { [weak self] in self?.close() }
        self.controller = controller
        let host = NSHostingView(rootView: Self.content(controller))
        // A fixed size, set before placing: a size that grows after layout would push the panel off centre.
        let size = NSSize(
            width: CommandPalette.width, height: CommandPalette.height)
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        panel.setContentSize(size)
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            panel.setFrameOrigin(
                NSPoint(x: frame.midX - size.width / 2, y: frame.maxY - frame.height * 0.18 - size.height)
            )
        }
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { panel.invalidateShadow() }
        // The field can only take focus once the panel is key: ask again then.
        DispatchQueue.main.async { controller.focusRequest += 1 }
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
            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        // The system's shadow, which follows the rounded content: soft, and never cut off at the window's edge.
        panel.hasShadow = true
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
            .glass(radius: radius)
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.primary.opacity(0.12))
            )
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

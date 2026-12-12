import AppKit
import BallastCore
import KeyboardShortcuts
import SwiftUI

extension KeyboardShortcuts.Name {
    /// Starts the last project, or stops the running timer, from any app.
    static let toggleTimer = Self("toggleTimer", initial: .init(.t, modifiers: [.control, .option]))
    /// Opens the quick-entry panel from any app.
    static let quickEntry = Self("quickEntry", initial: .init(.space, modifiers: [.control, .option]))
}

enum ShortcutText {
    static var toggleTimer: String { KeyboardShortcuts.getShortcut(for: .toggleTimer)?.description ?? "" }
    static var quickEntry: String { KeyboardShortcuts.getShortcut(for: .quickEntry)?.description ?? "" }
}

/// The command palette in a panel over every app, like Raycast: type "1h30 review Ellie", press Return.
@MainActor
final class QuickEntryWindow {
    static let shared = QuickEntryWindow()
    private var panel: NSPanel?

    func toggle(model: AppModel) {
        if panel?.isVisible == true { close() } else { show(model: model) }
    }

    func show(model: AppModel) {
        let panel = panel ?? make(model: model)
        self.panel = panel
        // A fresh palette each time: empty query, focus in the field.
        panel.contentView = host(model: model)
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(
                NSPoint(
                    x: frame.midX - panel.frame.width / 2, y: frame.maxY - frame.height * 0.16 - panel.frame.height))
        }
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    func close() { panel?.orderOut(nil) }

    private func make(model: AppModel) -> NSPanel {
        let panel = KeyPanel(
            contentRect: NSRect(x: 0, y: 0, width: 688, height: 480),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.hidesOnDeactivate = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isOpaque = false
        return panel
    }

    private func host(model: AppModel) -> NSView {
        let host = NSHostingView(
            rootView: QuickEntryPanel(model: model, close: { [weak self] in self?.close() }).tint(Theme.accent))
        host.sizingOptions = [.preferredContentSize]
        return host
    }
}

private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}

/// The command palette, floating over every app.
private struct QuickEntryPanel: View {
    let model: AppModel
    let close: () -> Void
    private static let radius: CGFloat = 18

    var body: some View {
        CommandPalette(model: model, close: close)
            .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
            .glass(.panel, radius: Self.radius)
            .lightRing(Theme.accent, radius: Self.radius)
            .panelShadow()
            .padding(24)
    }
}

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

/// A floating panel over every app, like Spotlight: type "1h30 review Ellie", press Return.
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
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.maxY - frame.height * 0.28))
        }
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    func close() { panel?.orderOut(nil) }

    private func make(model: AppModel) -> NSPanel {
        let panel = KeyPanel(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 120),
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
        let host = NSHostingView(
            rootView: QuickEntryPanel(model: model, close: { [weak self] in self?.close() }).tint(Theme.accent))
        host.sizingOptions = [.preferredContentSize]
        panel.contentView = host
        return panel
    }
}

private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}

private struct QuickEntryPanel: View {
    let model: AppModel
    let close: () -> Void
    private static let radius: CGFloat = 16

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "clock.badge.plus").foregroundStyle(.secondary)
                Text("Quick entry").font(.headline)
                Spacer()
                if let running = model.running {
                    ProjectMark(tint: model.project(running.projectId)?.tint ?? Theme.accent)
                    Text(model.label(running.projectId)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                KeyCap("esc")
            }
            QuickEntryField(model: model, onDone: close)
            Text("A duration or a time range records a session; without one, a timer starts. “yesterday” works too.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 560)
        .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .glass(.panel, radius: Self.radius)
        .lightRing(Theme.accent, radius: Self.radius)
    }
}

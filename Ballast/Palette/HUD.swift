import AppKit
import SwiftUI

/// A confirmation for a moment, with Undo when the action can be taken back.
struct Toast: Identifiable {
    let id = UUID()
    let message: String
    var detail: String? = nil
    var symbol = "checkmark.circle.fill"
    var undo: (() -> Void)? = nil
}

/// What the model asks the interface to show. The app wires it to the HUD and the palette.
@MainActor
struct Presenter {
    var toast: (Toast) -> Void = { _ in }
    var editor: (EntryEditorRequest) -> Void = { _ in }
}

/// Raycast's HUD: a pill near the bottom of the screen that confirms what a shortcut or the palette did, then
/// fades. It never takes focus; Undo is a click away while it shows.
@MainActor
final class HUDWindow {
    static let shared = HUDWindow()
    private var panel: NSPanel?
    private var hide: Task<Void, Never>?

    func show(_ toast: Toast) {
        let panel = panel ?? make()
        self.panel = panel
        let host = NSHostingView(
            rootView: HUDView(toast: toast) { [weak self] in
                toast.undo?()
                self?.dismiss()
            }
            .tint(Theme.accent))
        host.sizingOptions = [.preferredContentSize]
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(
                NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.minY + frame.height * 0.12))
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            panel.animator().alphaValue = 1
        }
        hide?.cancel()
        hide = Task { [weak self] in
            try? await Task.sleep(for: .seconds(toast.undo == nil ? 2 : 5))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    func dismiss() {
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            panel.animator().alphaValue = 0
        } completionHandler: {
            Task { @MainActor in if panel.alphaValue == 0 { panel.orderOut(nil) } }
        }
    }

    private func make() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 44),
            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        return panel
    }
}

struct HUDView: View {
    let toast: Toast
    let undo: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.symbol)
                .foregroundStyle(toast.symbol.hasPrefix("checkmark") ? Theme.positive : Theme.accent)
            VStack(alignment: .leading, spacing: 0) {
                Text(toast.message).font(.callout.weight(.semibold))
                if let detail = toast.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if toast.undo != nil {
                Divider().frame(height: 18)
                Button("Undo", action: undo).buttonStyle(.plain).font(.callout.weight(.semibold))
                    .foregroundStyle(Theme.accent)
            }
        }
        .padding(.horizontal, 16).frame(minHeight: 44)
        .fixedSize()
        .glass(.panel, radius: 22)
        .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
        .padding(18)
    }
}

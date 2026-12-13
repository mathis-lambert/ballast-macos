import AppKit
import BallastCore
import SwiftUI

/// How the menu-bar item reads while a timer runs. At rest it is always the mark.
enum MenuBarStyle: String, CaseIterable, Identifiable {
    /// The mark, with a dot in the project's colour.
    case icon
    /// The dot and the elapsed time.
    case time
    /// The dot, the project and the elapsed time.
    case project
    var id: String { rawValue }
    var title: String {
        switch self {
        case .icon: String(localized: "Icon only")
        case .time: String(localized: "Elapsed time")
        case .project: String(localized: "Project and time")
        }
    }
}

/// Ballast's mark (src/core/brand.ts in the server repository) on its 32-unit grid, fitted to the frame.
struct BrandMark: Shape, Sendable {
    nonisolated static let bounds = CGRect(x: 7.25, y: 3, width: 17.5, height: 26)

    nonisolated func path(in rect: CGRect) -> Path {
        let scale = min(rect.width / Self.bounds.width, rect.height / Self.bounds.height)
        let transform = CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -Self.bounds.midX, y: -Self.bounds.midY)
        return Path(Self.cgPath).applying(transform)
    }

    nonisolated(unsafe) static let cgPath: CGPath = {
        let path = CGMutablePath()
        func bowl(x: CGFloat, top: CGFloat, right: CGFloat, radius: CGFloat) {
            path.move(to: CGPoint(x: x, y: top))
            path.addLine(to: CGPoint(x: right, y: top))
            path.addArc(
                center: CGPoint(x: right, y: top + radius), radius: radius, startAngle: -.pi / 2,
                endAngle: .pi / 2, clockwise: false)
            path.addLine(to: CGPoint(x: x, y: top + 2 * radius))
            path.closeSubpath()
        }
        bowl(x: 7.25, top: 3, right: 15.5, radius: 5.25)
        bowl(x: 10.5, top: 6, right: 15.5, radius: 2.25)  // the upper counter (even-odd)
        bowl(x: 7.25, top: 15, right: 17.75, radius: 7)
        return path
    }()
}

/// The images of the menu-bar item, drawn once: the mark as a template (it follows the menu bar's colour),
/// and project dots in colour.
@MainActor
enum MenuBarImages {
    /// The mark, 15 pt tall; `dot` adds a coloured dot at its lower right, `slashed` the offline sign.
    static func mark(dot: NSColor? = nil, offline: Bool = false) -> NSImage {
        let key = "\(dot?.description ?? "-")\(offline)"
        if let cached = cache[key] { return cached }
        let size = NSSize(width: dot == nil ? 11 : 15, height: 16)
        let image = NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let height: CGFloat = 14
            let scale = height / BrandMark.bounds.height
            context.saveGState()
            context.translateBy(x: 0.5, y: 1)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -BrandMark.bounds.minX, y: -BrandMark.bounds.minY)
            context.addPath(BrandMark.cgPath)
            context.setFillColor(NSColor.black.withAlphaComponent(offline ? 0.45 : 1).cgColor)
            context.fillPath(using: .evenOdd)
            context.restoreGState()
            if let dot {
                let rect = NSRect(x: size.width - 7, y: size.height - 7, width: 6, height: 6)
                context.setBlendMode(.clear)
                context.fillEllipse(in: rect.insetBy(dx: -1.5, dy: -1.5))
                context.setBlendMode(.normal)
                context.setFillColor(dot.cgColor)
                context.fillEllipse(in: rect)
            }
            return true
        }
        // A coloured dot can't be a template; without one the mark follows the menu bar.
        image.isTemplate = dot == nil
        cache[key] = image
        return image
    }

    /// A 7 pt dot in the project's colour, before the elapsed time.
    static func dot(_ color: NSColor, hollow: Bool = false) -> NSImage {
        let key = "dot\(color.description)\(hollow)"
        if let cached = cache[key] { return cached }
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            let path = NSBezierPath(ovalIn: rect.insetBy(dx: 0.75, dy: 0.75))
            if hollow {
                color.setStroke()
                path.lineWidth = 1.5
                path.stroke()
            } else {
                color.setFill()
                path.fill()
            }
            return true
        }
        image.isTemplate = false
        cache[key] = image
        return image
    }

    private static var cache: [String: NSImage] = [:]
}

/// The menu-bar item: the mark at rest; while a timer runs, the project's dot and, as chosen in Settings, the
/// elapsed time and the project. Offline, the mark fades and the dot is hollow.
struct MenuBarLabel: View {
    let model: AppModel
    @Environment(\.openSettings) private var settings

    var body: some View {
        label.onAppear { SettingsOpener.action = settings }
    }

    @ViewBuilder private var label: some View {
        if let running = model.running {
            let color = NSColor(model.project(running.projectId)?.tint ?? Theme.accent)
            let elapsed = Display.clock(running.seconds(at: model.now))
            switch model.menuBarStyle {
            case .icon:
                Image(nsImage: MenuBarImages.mark(dot: color, offline: model.isOffline))
                    .accessibilityLabel("Timer running, \(Display.duration(running.seconds(at: model.now)))")
            case .time, .project:
                HStack(spacing: 5) {
                    Image(nsImage: MenuBarImages.dot(color, hollow: model.isOffline))
                    Text(verbatim: model.menuBarStyle == .project ? "\(short(running)) \(elapsed)" : elapsed)
                        .monospacedDigit()
                }
                .accessibilityLabel("Timer running, \(Display.duration(running.seconds(at: model.now)))")
            }
        } else {
            Image(nsImage: MenuBarImages.mark(offline: model.isOffline))
                .accessibilityLabel(model.isOffline ? "Ballast, offline" : "Ballast")
        }
    }

    /// The project's name, cut to stay a menu-bar item.
    private func short(_ entry: TimeEntry) -> String {
        let name = model.project(entry.projectId)?.name ?? ""
        return name.count > 18 ? String(name.prefix(17)) + "…" : name
    }
}

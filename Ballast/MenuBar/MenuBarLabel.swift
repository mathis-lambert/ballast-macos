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

/// The images of the menu-bar item, drawn once per colour: the mark as a template (it follows the menu bar's
/// colour), and project dots in colour. Keyed by the project's colour name: twelve colours, a bounded cache.
@MainActor
enum MenuBarImages {
    /// The mark, 14 pt tall; `dot` (a project colour name) adds a coloured dot at its lower right.
    static func mark(dot: String? = nil, offline: Bool = false) -> NSImage {
        cached("mark-\(dot ?? "-")-\(offline)") {
            let color = dot.map { NSColor(ProjectTint.color($0)) }
            let size = NSSize(width: color == nil ? 11 : 15, height: 16)
            let image = NSImage(size: size, flipped: true) { _ in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                let scale = 14 / BrandMark.bounds.height
                context.saveGState()
                context.translateBy(x: 0.5, y: 1)
                context.scaleBy(x: scale, y: scale)
                context.translateBy(x: -BrandMark.bounds.minX, y: -BrandMark.bounds.minY)
                context.addPath(BrandMark.cgPath)
                context.setFillColor(NSColor.black.withAlphaComponent(offline ? 0.45 : 1).cgColor)
                context.fillPath(using: .evenOdd)
                context.restoreGState()
                if let color {
                    let rect = NSRect(x: size.width - 7, y: size.height - 7, width: 6, height: 6)
                    context.setBlendMode(.clear)
                    context.fillEllipse(in: rect.insetBy(dx: -1.5, dy: -1.5))
                    context.setBlendMode(.normal)
                    context.setFillColor(color.cgColor)
                    context.fillEllipse(in: rect)
                }
                return true
            }
            // A coloured dot can't be a template; without one the mark follows the menu bar.
            image.isTemplate = color == nil
            return image
        }
    }

    /// An 8 pt dot in a project colour, before the elapsed time; hollow while offline.
    static func dot(_ name: String, hollow: Bool = false) -> NSImage {
        cached("dot-\(name)-\(hollow)") {
            let color = NSColor(ProjectTint.color(name))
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
            return image
        }
    }

    private static var cache: [String: NSImage] = [:]
    private static func cached(_ key: String, make: () -> NSImage) -> NSImage {
        if let image = cache[key] { return image }
        let image = make()
        cache[key] = image
        return image
    }
}

/// What the menu-bar item shows, read in the app's body: a `MenuBarExtra` label only redraws when the scene
/// itself observes the values it depends on.
struct MenuBarReading: Equatable {
    var style: MenuBarStyle
    var offline: Bool
    /// The running project's colour name, nil at rest.
    var color: String?
    var elapsed = ""
    var spoken = ""
    var project = ""

    @MainActor init(_ model: AppModel) {
        style = model.menuBarStyle
        offline = model.isOffline
        guard let running = model.running else { return }
        let project = model.project(running.projectId)
        let seconds = running.seconds(at: model.now)
        color = project?.color ?? "slate"
        elapsed = Display.clock(seconds)
        spoken = Display.duration(seconds)
        let name = project?.name ?? ""
        self.project = name.count > 18 ? String(name.prefix(17)) + "…" : name
    }
}

/// The menu-bar item: the mark at rest; while a timer runs, the project's dot and, as chosen in Settings, the
/// elapsed time and the project. Offline, the mark fades and the dot is hollow.
struct MenuBarLabel: View {
    let reading: MenuBarReading
    @Environment(\.openSettings) private var settings

    var body: some View {
        label.onAppear { SettingsOpener.action = settings }
    }

    @ViewBuilder private var label: some View {
        if let color = reading.color {
            Group {
                switch reading.style {
                case .icon:
                    Image(nsImage: MenuBarImages.mark(dot: color, offline: reading.offline))
                case .time, .project:
                    HStack(spacing: 5) {
                        Image(nsImage: MenuBarImages.dot(color, hollow: reading.offline))
                        Text(
                            verbatim: reading.style == .project
                                ? "\(reading.project) \(reading.elapsed)" : reading.elapsed
                        )
                        .monospacedDigit()
                    }
                }
            }
            .accessibilityLabel("Timer running, \(reading.spoken)")
        } else {
            Image(nsImage: MenuBarImages.mark(offline: reading.offline))
                .accessibilityLabel(reading.offline ? "Ballast, offline" : "Ballast")
        }
    }
}

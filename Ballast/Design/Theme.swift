import AppKit
import BallastCore
import SwiftUI

/// Design tokens, from Timeit's design system (see DESIGN.md).
enum Theme {
    /// The app accent declared in the asset catalog (`NSAccentColorName`); follows the user's system accent.
    static let accent = Color.accentColor
    static let positive = Color(light: 0x16855C, dark: 0x4CC994)
    static let warning = Color(light: 0xB7800F, dark: 0xE2B456)
    static let danger = Color(light: 0xC4321F, dark: 0xF07A58)
    static let divider = Color.primary.opacity(0.08)
    static let hairline = Color.primary.opacity(0.06)
    static let cardRadius: CGFloat = 12
    /// The menu-bar panel's surface, and a well inside it.
    static let panel = Color(light: 0xF6F6F7, dark: 0x1E1E21)
    static let well = Color(light: 0xFFFFFF, dark: 0x27272B)
    static let rowRadius: CGFloat = 8
}

enum Motion {
    static let shell = Animation.spring(duration: 0.28, bounce: 0.08)
    static let quick = Animation.easeOut(duration: 0.14)
}

extension View {
    /// Animates `value` changes with the shell spring, or not at all with Reduce Motion.
    func shellAnimation(value: some Equatable) -> some View { modifier(ShellAnimation(value: value)) }
}

private struct ShellAnimation<Value: Equatable>: ViewModifier {
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : Motion.shell, value: value)
    }
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(
            nsColor: NSColor(name: nil) { appearance in
                let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
                return NSColor(
                    srgbRed: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255,
                    blue: Double(value & 255) / 255, alpha: 1)
            })
    }
}

/// Ballast's twelve project colours (`PROJECT_COLORS`), each with a dark sibling.
enum ProjectTint {
    static func color(_ name: String) -> Color {
        switch name {
        case "coral": Color(light: 0xD9532F, dark: 0xF07A58)
        case "orange": Color(light: 0xD9731A, dark: 0xF2A057)
        case "gold": Color(light: 0xB7800F, dark: 0xE2B456)
        case "lime": Color(light: 0x6E9A1C, dark: 0xA7D45A)
        case "green": Color(light: 0x1C8A63, dark: 0x5BC79A)
        case "teal": Color(light: 0x168383, dark: 0x4FC4C4)
        case "cyan": Color(light: 0x1B87B5, dark: 0x5BBDE8)
        case "blue": Color(light: 0x2F6FD6, dark: 0x6EA2F2)
        case "indigo": Color(light: 0x4F55C9, dark: 0x8B90EE)
        case "purple": Color(light: 0x7E58C9, dark: 0xA88BE6)
        case "pink": Color(light: 0xC74B86, dark: 0xEC86B6)
        default: Color(light: 0x64748B, dark: 0x94A3B8)
        }
    }
}

extension Project {
    var tint: Color { ProjectTint.color(color) }
}

enum Display {
    /// "1:02:05" with seconds, "1h 02" without.
    static func duration(_ seconds: TimeInterval, seconds showSeconds: Bool = false) -> String {
        let total = Int(max(0, seconds))
        if showSeconds { return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60) }
        return String(format: "%dh %02d", total / 3600, total / 60 % 60)
    }
    /// "1:23", the menu-bar reading.
    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        return String(format: "%d:%02d", total / 3600, total / 60 % 60)
    }
    static func hours(_ seconds: TimeInterval) -> String {
        (Decimal(seconds) / 3600).rounded(1).formatted(.number.precision(.fractionLength(0...1))) + " h"
    }
    static func money(_ value: Decimal, currency: String) -> String {
        value.formatted(.currency(code: currency).precision(.fractionLength(0)))
    }
    static func time(_ date: Date, zone: TimeZone) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: zone))
    }
    static func range(_ entry: TimeEntry, zone: TimeZone) -> String {
        "\(time(entry.startedAt, zone: zone))–\(entry.endedAt.map { time($0, zone: zone) } ?? String(localized: "now"))"
    }
    static func weekday(_ date: Date, zone: TimeZone) -> String {
        date.formatted(Date.FormatStyle(timeZone: zone).weekday(.narrow))
    }
    static func dayAndTime(_ date: Date, zone: TimeZone) -> String {
        date.formatted(Date.FormatStyle(timeZone: zone).weekday(.abbreviated).hour().minute())
    }
}

extension TimeEntry {
    var displayTitle: String { title.isEmpty ? String(localized: "No description") : title }
}

// MARK: - Surfaces

extension View {
    /// A card: a bordered surface with a faint shadow.
    func card(padding: CGFloat = 14) -> some View {
        self.padding(padding)
            .background(Control.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Control.border))
            .shadow(color: .black.opacity(0.04), radius: 2, y: 1)
    }
    /// Secondary label above a value or for a column.
    func fieldLabel() -> some View { font(.subheadline).foregroundStyle(.secondary) }
    /// Hover feedback for menu-like rows in the menu-bar panel.
    func hoverHighlight() -> some View { modifier(HoverHighlight()) }
}

private struct HoverHighlight: ViewModifier {
    @State private var hovered = false
    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous)
                    .fill(Color.primary.opacity(hovered ? 0.07 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous))
            .onHover { hovered = $0 }
    }
}

struct ProjectMark: View {
    let tint: Color
    var size: CGFloat = 8
    var body: some View {
        Circle().fill(tint).frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct KeyCap: View {
    let keys: String
    var onInk = false
    init(_ keys: String, onInk: Bool = false) {
        self.keys = keys
        self.onInk = onInk
    }
    var body: some View {
        Text(keys)
            .font(.caption.weight(.medium))
            .foregroundStyle(onInk ? Control.onInk.opacity(0.7) : .secondary)
            .padding(.horizontal, 5).frame(minWidth: 20, minHeight: 18)
            .background(
                onInk ? Control.onInk.opacity(0.15) : Control.muted,
                in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

/// A full-width row that highlights under the pointer, like a menu item.
struct MenuRow<Label: View>: View {
    let action: () -> Void
    @ViewBuilder var label: Label
    var body: some View {
        Button(action: action) {
            label.frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .hoverHighlight()
        }
        .buttonStyle(.plain)
    }
}

/// A section title in the panel, with an optional value on the right.
struct SectionHeader: View {
    let title: String
    var value: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            Spacer()
            if let value { Text(value).font(.subheadline).monospacedDigit().foregroundStyle(.secondary) }
        }
    }
}

import SwiftUI

// The content's own controls, after shadcn/ui: crisp 1 pt borders, a neutral ink primary, quiet fills,
// a 3 pt focus ring and one radius family. The window, sidebar, toolbar and Settings stay native.

enum Control {
    static let height: CGFloat = 30
    static let radius: CGFloat = 7
    /// The only border color, for fields, outline buttons, cards and table rules.
    static let border = Color(light: 0xE4E4E7, dark: 0x3A3A3F)
    /// Neutral fills: `muted` at rest (secondary buttons, tabs), `hover` under the pointer.
    static let muted = Color(light: 0xF4F4F5, dark: 0x2C2C30)
    static let hover = Color.primary.opacity(0.05)
    static let pressed = Color.primary.opacity(0.10)
    /// The highlighted line of a list, the row under the pointer in a menu.
    static let selected = Color.primary.opacity(0.075)
    /// Raised surfaces: cards, the selected tab, outline buttons and fields.
    static let surface = Color(light: 0xFFFFFF, dark: 0x1F1F22)
    /// Ink for the primary button and its inverse for the label.
    static let ink = Color(light: 0x18181B, dark: 0xFAFAFA)
    static let onInk = Color(light: 0xFAFAFA, dark: 0x18181B)
}

extension View {
    /// The faint shadow under fields and outline buttons.
    func shadowXS() -> some View { shadow(color: .black.opacity(0.05), radius: 1, y: 1) }
}

// MARK: - Buttons

/// Every content button. `primary`: the one main action of a context, in ink. `outline`: a bordered surface.
/// `ghost`: no fill until the pointer is over it. `destructiveGhost`: a red text action beside a form's buttons.
struct BallastButtonStyle: ButtonStyle {
    enum Kind { case primary, outline, ghost, destructiveGhost }
    var kind: Kind = .outline

    func makeBody(configuration: Configuration) -> some View {
        StyledButton(configuration: configuration, kind: kind)
    }

    private struct StyledButton: View {
        let configuration: Configuration
        let kind: Kind
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Control.radius, style: .continuous)
            configuration.label
                .font(.body.weight(.medium))
                .lineLimit(1)
                .labelStyle(ButtonLabelStyle())
                .foregroundStyle(foreground)
                .padding(.horizontal, kind == .ghost || kind == .destructiveGhost ? 8 : 12)
                .frame(minHeight: Control.height)
                .background(background, in: shape)
                .overlay {
                    if kind == .outline { shape.strokeBorder(Control.border) }
                }
                .overlay {
                    // Hover and press tint whatever fill sits underneath, the ink included.
                    shape.fill(
                        configuration.isPressed ? Control.pressed : hovered && isEnabled ? Control.hover : .clear
                    )
                    .blendMode(kind == .primary ? .plusLighter : .normal)
                }
                .shadow(color: .black.opacity(kind == .primary || kind == .outline ? 0.05 : 0), radius: 1, y: 1)
                .contentShape(shape)
                .opacity(isEnabled ? 1 : 0.45)
                .onHover { hovered = $0 }
                .animation(.easeOut(duration: 0.12), value: hovered)
        }

        private var background: Color {
            switch kind {
            case .primary: Control.ink
            case .outline: Control.surface
            case .ghost, .destructiveGhost: .clear
            }
        }
        private var foreground: Color {
            switch kind {
            case .primary: Control.onInk
            case .destructiveGhost: .red
            case .outline, .ghost: .primary
            }
        }
    }
}

/// Icon and title close together, as in a push button.
private struct ButtonLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

extension ButtonStyle where Self == BallastButtonStyle {
    static var primary: BallastButtonStyle { BallastButtonStyle(kind: .primary) }
    static var outline: BallastButtonStyle { BallastButtonStyle(kind: .outline) }
    static var ghost: BallastButtonStyle { BallastButtonStyle(kind: .ghost) }
}

/// A problem, in red, under the field it is about.
struct ErrorText: View {
    let message: String
    init(_ message: String) { self.message = message }
    var body: some View {
        Label(message, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(Theme.danger)
    }
}

/// A square icon-only ghost button, for row actions.
struct IconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).imageScale(.small).frame(width: 26, height: 26)
        }
        .buttonStyle(IconButtonStyle())
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct IconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { IconButtonBody(configuration: configuration) }
    private struct IconButtonBody: View {
        let configuration: Configuration
        @State private var hovered = false
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Control.radius - 1, style: .continuous)
            configuration.label
                .foregroundStyle(hovered ? .primary : .secondary)
                .background(shape.fill(configuration.isPressed ? Control.pressed : hovered ? Control.muted : .clear))
                .contentShape(shape)
                .onHover { hovered = $0 }
        }
    }
}

// MARK: - Fields

extension View {
    /// A plain text field drawn as Ballast's input: a bordered surface, and a 3 pt accent ring while focused.
    func ballastField() -> some View { modifier(FieldStyle()) }
    /// The input frame alone, for controls that are not text fields (date pickers, menus).
    func inputFrame(focused: Bool = false) -> some View { modifier(InputFrame(focused: focused)) }
}

private struct FieldStyle: ViewModifier {
    @FocusState private var focused: Bool
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .focused($focused)
            .inputFrame(focused: focused)
    }
}

private struct InputFrame: ViewModifier {
    let focused: Bool
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Control.radius, style: .continuous)
        content
            .padding(.horizontal, 10)
            .frame(height: Control.height)
            .background(Control.surface, in: shape)
            .overlay { shape.strokeBorder(focused ? Theme.accent : Control.border) }
            .background {
                if focused {
                    shape.stroke(Theme.accent.opacity(0.25), lineWidth: 6)
                }
            }
            .shadowXS()
            .animation(.easeOut(duration: 0.12), value: focused)
    }
}

/// A field with its label above, the way the editors lay out their inputs.
struct FieldRow<Content: View>: View {
    let label: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.subheadline.weight(.medium))
            content
        }
    }
}

// MARK: - Selects

/// A label and description on the left, a switch on the right.
struct SwitchRow: View {
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            Toggle(title, isOn: $isOn).toggleStyle(.switch).labelsHidden()
        }
        .padding(12)
        .overlay { RoundedRectangle(cornerRadius: Control.radius + 2, style: .continuous).strokeBorder(Control.border) }
    }
}

// MARK: - Badge

/// A small label for a state ("Not billable", "Running", "Offline").
struct Badge: View {
    let text: String
    var tint: Color? = nil
    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(tint ?? .secondary)
            .padding(.horizontal, 6).frame(height: 18)
            .background(
                (tint ?? .primary).opacity(tint == nil ? 0.06 : 0.12),
                in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

import SwiftUI

extension View {
    /// Liquid Glass under what floats over other apps (the palette), in a continuous rounded rectangle. No view
    /// applies `glassEffect` directly. With Reduce Transparency it becomes an opaque fill with a hairline.
    func glass(radius: CGFloat) -> some View { modifier(GlassSurface(radius: radius)) }

}

private struct GlassSurface: ViewModifier {
    let radius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if reduceTransparency || Self.opaqueForSnapshots {
            content.background {
                shape.fill(Color(nsColor: .windowBackgroundColor)).overlay { shape.strokeBorder(Theme.hairline) }
            }
        } else {
            content.glassEffect(.regular, in: shape)
        }
    }

    /// Offscreen snapshots can't draw glass; they draw the Reduce Transparency fill instead.
    private static let opaqueForSnapshots: Bool = {
        #if DEBUG
            ProcessInfo.processInfo.environment["BALLAST_SNAPSHOT_DIR"] != nil
        #else
            false
        #endif
    }()
}

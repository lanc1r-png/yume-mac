import SwiftUI
import AppKit

enum MacDesign {
    static let sidebarMin: CGFloat = 194
    static let sidebarIdeal: CGFloat = 238
    static let sidebarMax: CGFloat = 310
    static let windowMinWidth: CGFloat = 860
    static let windowMinHeight: CGFloat = 600
}

/// One live appearance source for the main window, Settings and AppKit-hosted windows.
struct MacAppearance: ViewModifier {
    @AppStorage("accent.hex") private var accentHex = Theme.defaultAccentHex
    @AppStorage("set.theme") private var appTheme = "system"

    private var scheme: ColorScheme? {
        switch appTheme {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    func body(content: Content) -> some View {
        let hex = AccentContrast.normalized(accentHex)
        return content
            .environment(\.yumeAccentHex, hex)
            .tint(Color(hex: hex))
            .preferredColorScheme(scheme)
    }
}

private struct YumeAccentKey: EnvironmentKey {
    static let defaultValue = AccentContrast.defaultHex
}

extension EnvironmentValues {
    var yumeAccentHex: String {
        get { self[YumeAccentKey.self] }
        set { self[YumeAccentKey.self] = newValue }
    }
}

/// Use glass for floating controls, not behind every list/card.
/// An opaque surface is used when transparency is disabled or contrast is increased.
private struct MacGlassSurface<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder func body(content: Content) -> some View {
        if reduceTransparency || contrast == .increased {
            content
                .background(Color(nsColor: .windowBackgroundColor), in: shape)
                .overlay(shape.stroke(Color.primary.opacity(0.35), lineWidth: 1))
        } else {
            if #available(macOS 26.0, *) {
                content.glassEffect(.regular, in: shape)
            } else {
                content
                    .background(.regularMaterial, in: shape)
                    .overlay(shape.stroke(Color.primary.opacity(0.12), lineWidth: 0.7))
            }
        }
    }
}

extension View {
    func macAppearance() -> some View { modifier(MacAppearance()) }
    func glassCapsule() -> some View { glassShape(Capsule()) }
    func glassShape<S: Shape>(_ shape: S) -> some View {
        modifier(MacGlassSurface(shape: shape))
    }
}

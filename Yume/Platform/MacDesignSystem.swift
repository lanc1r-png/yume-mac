import SwiftUI
import AppKit
import YumeCore

enum MacDesign {
    static let sidebarMin: CGFloat = 194
    static let sidebarIdeal: CGFloat = 238
    static let sidebarMax: CGFloat = 310
    static let windowMinWidth: CGFloat = 860
    static let windowMinHeight: CGFloat = 600
    static let panelRadius = CGFloat(YumeDesignTokens.desktopPanelRadius)
    static let posterRadius = CGFloat(YumeDesignTokens.posterRadius)
    static let mediaControl = CGFloat(YumeDesignTokens.mediaControl)
    static let cardGap = CGFloat(YumeDesignTokens.desktopCardGap)
    static func progress(_ value: Double?) -> Double? { YumeDesignTokens.progress(value) }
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

    private var policy: YumeDesignTokens.Surface {
        let native: Bool
        if #available(macOS 26.0, *) { native = true } else { native = false }
        return YumeDesignTokens.surface(nativeGlass: native, reduceTransparency: reduceTransparency, increasedContrast: contrast == .increased)
    }

    @ViewBuilder func body(content: Content) -> some View {
        if policy == .opaque {
            content
                .background(Color(nsColor: .windowBackgroundColor), in: shape)
                .overlay(shape.stroke(Color.primary.opacity(0.35), lineWidth: 1).allowsHitTesting(false))
        } else {
            if #available(macOS 26.0, *) {
                content.glassEffect(.regular, in: shape)
            } else {
                content
                    .background(.regularMaterial, in: shape)
                    .overlay(shape.stroke(Color.primary.opacity(0.12), lineWidth: 0.7).allowsHitTesting(false))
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

/// Quiet solid surfaces for dense content, with no second glass layer.
private struct MacContentPanel: ViewModifier {
    let radius: CGFloat
    let featured: Bool
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background {
            shape.fill(opaque || contrast == .increased ? Color(nsColor: .windowBackgroundColor) : Theme.card)
                .overlay {
                    if featured && !opaque && contrast != .increased {
                        shape.fill(LinearGradient(colors: [Theme.accent.opacity(0.11), .clear],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                }
                .allowsHitTesting(false)
        }.overlay {
            shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.35 : 0.09), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

/// A dark appearance only for controls over artwork/video. No stacked fake-glass
/// shadows or overlays on native glass. Older OS and accessibility use a solid backing.
private struct MacMediaChrome<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder func body(content: Content) -> some View {
        if !opaque && contrast != .increased {
            if #available(macOS 26.0, *) {
                content.glassEffect(.regular, in: shape)
                    .environment(\.colorScheme, .dark)
            } else {
                solid(content)
            }
        } else {
            solid(content)
        }
    }
    private func solid(_ content: Content) -> some View {
        content.background(Color(red: 0.10, green: 0.10, blue: 0.12), in: shape)
            .overlay(shape.stroke(Color.white.opacity(contrast == .increased ? 0.45 : 0.18), lineWidth: 1)
                .allowsHitTesting(false))
            .environment(\.colorScheme, .dark)
    }
}

extension View {
    func macContentPanel(radius: CGFloat = MacDesign.panelRadius, featured: Bool = false) -> some View {
        modifier(MacContentPanel(radius: radius, featured: featured))
    }
    func macMediaChrome<S: Shape>(_ shape: S) -> some View {
        modifier(MacMediaChrome(shape: shape))
    }
}

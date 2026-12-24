import SwiftUI
import AVKit
import AVFoundation
import Foundation
import WebKit
import Security
import Network
import Combine
import ImageIO
import CoreImage
import UniformTypeIdentifiers
import PhotosUI
#if os(macOS)
import AppKit
#endif

// MARK: - Тема и общие элементы дизайна

enum Theme {
    static let defaultAccentHex = AccentContrast.defaultHex
    /// Акцентный цвет берётся из настроек и меняется на лету.
    private static var cachedHex = ""
    private static var cachedRawHex: String?
    private static var cachedColor = Color(hex: defaultAccentHex)
    private static var cachedSecondary = Color(hex: defaultAccentHex)

    /// Второй цвет фона: тот же акцент, сдвинутый по оттенку. Меняется вместе с акцентом.
    private static func shifted(_ hex: String) -> Color {
        let (h, s, b, _) = UIColor(Color(hex: hex)).hsb
        let nh = (h + 0.07).truncatingRemainder(dividingBy: 1)
        return Color(hue: Double(nh), saturation: Double(s), brightness: Double(b))
    }

    private static func refresh() {
        // Compare the stored value too: a view can update before didChange is delivered.
        let raw = UserDefaults.standard.string(forKey: "accent.hex") ?? defaultAccentHex
        guard raw != cachedRawHex else { return }
        cachedRawHex = raw
        let hex = AccentContrast.normalized(raw)
        if hex != cachedHex {
            cachedHex = hex
            cachedColor = Color(hex: hex)
            cachedSecondary = shifted(hex)
            rebuildPalette(UIColor(Color(hex: hex)))
        }
    }

    /// Смешивает два цвета: t = доля второго.
    static func mix(_ a: UIColor, _ b: UIColor, _ t: CGFloat) -> UIColor {
        let (r1, g1, b1, _) = a.rgba
        let (r2, g2, b2, _) = b.rgba
        return UIColor(red: r1 + (r2 - r1) * t, green: g1 + (g2 - g1) * t, blue: b1 + (b2 - b1) * t, alpha: 1)
    }

    private static var cachedBase = Color(uiColor: .systemBackground)
    private static var cachedCard = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(white: 1, alpha: 0.08) : UIColor(white: 0, alpha: 0.06) })
    private static var cachedChip = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(white: 1, alpha: 0.10) : UIColor(white: 0, alpha: 0.08) })
    /// «Серый с оттенком акцента» — для неактивных иконок и подписей
    private(set) static var mutedUI: UIColor = .secondaryLabel

    /// Нейтральная основа, лёгкий оттенок акцента в плашках.
    private static func rebuildPalette(_ acc: UIColor) {
        let lightBase = mix(UIColor(white: 0.97, alpha: 1), acc, 0.015)
        let darkBase = mix(UIColor(white: 0.105, alpha: 1), acc, 0.025)
        cachedBase = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? darkBase : lightBase })
        let lightCard = acc.withAlphaComponent(0.07)
        cachedCard = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.08) : lightCard })
        let lightChip = acc.withAlphaComponent(0.11)
        cachedChip = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.10) : lightChip })
        let lightMuted = mix(UIColor(white: 0.45, alpha: 1), acc, 0.25)
        mutedUI = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.55) : lightMuted }
    }

    static var accent2: Color { refresh(); return cachedSecondary }

    /// Цвета, которые сами подстраиваются под светлую и тёмную тему.
    static var card: Color { refresh(); return cachedCard }
    static var chip: Color { refresh(); return cachedChip }
    static var base: Color { refresh(); return cachedBase }
    static var muted: Color { refresh(); return Color(uiColor: mutedUI) }

    static var accent: Color { refresh(); return cachedColor }
}

/// Сайт сети Lib, с которым сейчас работает приложение (аниме или ранобэ).
struct LibSite: Hashable {
    let key: String
    let id: String
    let referer: String
    let origin: String
    let apiPath: String
    let postType: String
    let title: String

    var isRanobe: Bool { key == "ranobe" }
    var isManga: Bool { key == "manga" || key == "hentai" }
    var isHentai: Bool { key == "hentai" }
    /// Ранобэ и манга устроены одинаково: тайтл, тома и главы.
    var isBook: Bool { key != "anime" }

    static let anime = LibSite(key: "anime", id: "5", referer: "https://v5.animelib.org/",
                               origin: "https://v5.animelib.org", apiPath: "/anime",
                               postType: "anime", title: "Аниме")
    static let ranobe = LibSite(key: "ranobe", id: "3", referer: "https://ranobelib.me/",
                                origin: "https://ranobelib.me", apiPath: "/manga",
                                postType: "manga", title: "Ранобэ")

    static let manga = LibSite(key: "manga", id: "1", referer: "https://mangalib.me/",
                               origin: "https://mangalib.me", apiPath: "/manga",
                               postType: "manga", title: "Манга")

    static let hentai = LibSite(key: "hentai", id: "4", referer: "https://kz.hentailib.me/",
                                origin: "https://kz.hentailib.me", apiPath: "/manga",
                                postType: "manga", title: "Хентай")

    static var current: LibSite {
        switch UserDefaults.standard.string(forKey: "set.platform") {
        case "ranobe": return .ranobe
        case "manga": return .manga
        case "hentai": return .hentai
        default: return .anime
        }
    }
}

enum Settings {
    static func bool(_ key: String, _ def: Bool) -> Bool {
        (UserDefaults.standard.object(forKey: key) as? Bool) ?? def
    }
}

extension Color {
    init(hex: String) {
        let t = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var v: UInt64 = 0
        Scanner(string: t).scanHexInt64(&v)
        self.init(red: Double((v >> 16) & 255) / 255,
                  green: Double((v >> 8) & 255) / 255,
                  blue: Double(v & 255) / 255)
    }

    var hexString: String {
        let (r, g, b, _) = UIColor(self).rgba
        return String(format: "%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }
}

struct AppBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.yumeAccentHex) private var accentHex

    var body: some View {
        let dark = scheme == .dark
        ZStack {
            // Keep the content canvas neutral. Covers belong to title headers.
            Color(white: dark ? 0.105 : 0.97)
            if contrast != .increased {
                RadialGradient(colors: [Color(hex: accentHex).opacity(dark ? 0.075 : 0.045), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 340)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

struct Chip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.yumeAccentHex) private var accentHex

    var body: some View {
        Button { Haptics.select(); action() } label: {
            Text(title)
                .font(.subheadline)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .foregroundStyle(selected ? (AccentContrast.usesDarkText(accentHex) ? Color.black : Color.white) : Color.primary)
                .background(selected ? AnyShapeStyle(Color(hex: accentHex)) : AnyShapeStyle(Theme.chip), in: Capsule())
        }
        .buttonStyle(.pressable)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct Pill: View {
    let icon: String
    let text: String
    var body: some View {
        Label(text, systemImage: icon)
            .font(.caption)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Theme.chip, in: Capsule())
    }
}

// MARK: - Страница тайтла: общие детали оформления
struct GlassPill: View {
    let icon: String
    let text: String
    var tint: Color? = nil
    var body: some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint ?? Color.primary)
            .padding(.horizontal, 11).padding(.vertical, 6)
            .glassCapsule()
    }
}

/// Shared macOS title header: the cover stays proportional, the content
/// determines the height, and the artwork tint is confined to this card.
struct TitleHero: View {
    let cover: URL?
    let title: String
    let subtitle: String?
    let pills: [(String, String)]
    var action: AnyView? = nil
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var width: CGFloat = 800

    private var compact: Bool { width < 650 }
    private var stacked: Bool { width < 410 }
    private var coverWidth: CGFloat { compact ? 124 : 166 }

    private var poster: some View {
        RemoteImage(url: cover, maxPixel: 600)
            .frame(width: coverWidth, height: coverWidth * 1.5)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(scheme == .dark ? 0.28 : 0.12), radius: 10, y: 5)
            .accessibilityHidden(true)
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(compact ? .title2.weight(.bold) : .title.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            if !pills.isEmpty {
                FlowLayout(spacing: 7) {
                    ForEach(Array(pills.enumerated()), id: \.offset) { _, p in
                        Label(p.1, systemImage: p.0)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(p.0 == "star.fill" ? (scheme == .dark ? Color.yellow : Color(red: 0.48, green: 0.31, blue: 0.0)) : Color.primary)
                            .lineLimit(1).frame(maxWidth: 230)
                            .padding(.horizontal, 9).padding(.vertical, 6)
                            .background(Theme.base.opacity(0.85), in: Capsule())
                            .overlay { Capsule().strokeBorder(Color.primary.opacity(0.09), lineWidth: 1).allowsHitTesting(false) }
                            .help(p.1)
                    }
                }
            }
            if let action { action.padding(.top, 4) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
            : AnyLayout(HStackLayout(alignment: .center, spacing: compact ? 16 : 24))
        layout {
            poster
            metadata
        }
        .padding(compact ? 16 : 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                Theme.base
                Theme.card
                if contrast != .increased {
                    CoverTintLayer(url: cover, strength: scheme == .dark ? 0.34 : 0.22, horizontal: true)
                    LinearGradient(colors: [.clear, Theme.base.opacity(0.85)],
                                   startPoint: .leading, endPoint: .trailing)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .allowsHitTesting(false)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18).strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

struct PrimaryActionButton: View {
    let icon: String
    let title: String
    let action: () -> Void
    @Environment(\.yumeAccentHex) private var accentHex
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.headline)
                Text(title).font(.subheadline.weight(.semibold))
                    .lineLimit(2).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(AccentContrast.usesDarkText(accentHex) ? Color.black : Color.white)
            .padding(.horizontal, 18).padding(.vertical, 10)
            .frame(minHeight: 42)
            .background(Color(hex: accentHex), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.pressable)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct GenreStrip: View {
    let genres: [NamedItem]
    var tags: [NamedItem] = []
    @State private var allTags = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !genres.isEmpty {
                Text("Жанры").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                FlowLayout(spacing: 7) {
                    ForEach(Array(genres.enumerated()), id: \.offset) { _, g in
                        Button {
                            guard let id = g.id else { return }
                            Haptics.tap()
                            AppRouter.shared.openCatalog(genre: id)
                        } label: {
                            Text(g.title)
                                .font(.caption.weight(.medium))
                                .lineLimit(1).frame(maxWidth: 210)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(Theme.accent.opacity(0.16), in: Capsule())
                        }
                        .buttonStyle(.pressable)
                        .disabled(g.id == nil)
                        .help(g.title)
                    }
                }
            }
            if !tags.isEmpty {
                Text("Теги").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                FlowLayout(spacing: 7) {
                    ForEach(Array((allTags ? tags : Array(tags.prefix(8))).enumerated()), id: \.offset) { _, t in
                        Button {
                            guard let id = t.id else { return }
                            Haptics.tap()
                            AppRouter.shared.openCatalog(tag: id)
                        } label: {
                            Text("#" + t.title)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1).frame(maxWidth: 210)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(Theme.chip, in: Capsule())
                        }
                        .buttonStyle(.pressable)
                        .disabled(t.id == nil)
                        .help(t.title)
                    }
                }
                if tags.count > 8 {
                    Button(allTags ? "Свернуть теги" : "Ещё \(tags.count - 8) тегов") { allTags.toggle() }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.accent)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SummaryCard: View {
    let text: String
    @Binding var expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var collapsedHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    private var descriptionText: some View {
        Text(text).font(.callout).lineSpacing(4)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Описание").font(.headline).accessibilityAddTraits(.isHeader)
            descriptionText
                .lineLimit(expanded ? nil : 5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                    if !expanded { collapsedHeight = $0 }
                }
                .background(alignment: .topLeading) {
                    // Measure the full text at the same width, without affecting layout.
                    descriptionText.lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .hidden()
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
                .textSelection(.enabled)
            if expanded || (collapsedHeight > 0 && fullHeight > collapsedHeight + 1) {
                Button(expanded ? "Свернуть" : "Читать полностью") {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { expanded.toggle() }
                }
                .buttonStyle(.plain)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.accent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A reading-width description and a tag column on wider windows.
/// A single column on smaller windows retains the same controls and state.
struct TitleOverview: View {
    let summary: String?
    let genres: [NamedItem]
    let tags: [NamedItem]
    @Binding var expanded: Bool
    @State private var width: CGFloat = 0

    private var hasSummary: Bool { !(summary ?? "").isEmpty }
    private var hasTags: Bool { !genres.isEmpty || !tags.isEmpty }

    var body: some View {
        if hasSummary || hasTags {
            let columns = width >= 820 && hasSummary && hasTags
            let layout = columns ? AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
            layout {
                if let summary, !summary.isEmpty {
                    SummaryCard(text: summary, expanded: $expanded)
                        .padding(18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
                }
                if hasTags {
                    GenreStrip(genres: genres, tags: tags)
                        .padding(18)
                        .frame(maxWidth: columns ? 320 : .infinity, alignment: .leading)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }
    }
}

/// Раскладка «теги в несколько строк».
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, width: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > maxW && x > 0 { y += rowH + spacing; x = 0; rowH = 0 }
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
            width = max(width, x - spacing)
        }
        return CGSize(width: width, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > bounds.maxX && x > bounds.minX { y += rowH + spacing; x = bounds.minX; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
    }
}


// The scroll view itself still fills the native window; text and rows keep a
// readable maximum width, on both built-in and external displays.
extension View {
    func titleDetailColumn() -> some View {
        padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: 1120, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .top)
    }
}

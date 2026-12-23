import Foundation

/// Stable route IDs keep existing AppRouter / persisted debug preferences compatible.
enum MacRoute: Int, CaseIterable {
    case home = 0, catalog = 1, favorites = 2, profile = 3, settings = 4, downloads = 5, collections = 6, statistics = 7
}

enum MacPlatform: String, CaseIterable, Identifiable {
    case anime, manga, ranobe, hentai
    var id: String { rawValue }
    var title: String {
        switch self {
        case .anime: return "Аниме"
        case .manga: return "Манга"
        case .ranobe: return "Ранобэ"
        case .hentai: return "Хентай"
        }
    }
    var icon: String {
        switch self {
        case .anime: return "play.rectangle"
        case .manga: return "books.vertical"
        case .ranobe: return "text.book.closed"
        case .hentai: return "flame"
        }
    }
    var siteName: String {
        switch self {
        case .anime: return "AnimeLib"
        case .manga: return "MangaLib"
        case .ranobe: return "RanobeLib"
        case .hentai: return "HentaiLib"
        }
    }
    var supportsDownloads: Bool { self != .anime }
}

enum MacNavigationPolicy {
    static func platform(_ raw: String?) -> MacPlatform {
        raw.flatMap(MacPlatform.init(rawValue:)) ?? .anime
    }

    static func route(_ raw: Int, platform: MacPlatform) -> MacRoute {
        guard let route = MacRoute(rawValue: raw) else { return .home }
        return route == .downloads && !platform.supportsDownloads ? .home : route
    }

    /// Retire the movie route without erasing any legacy data or saved titles.
    static func migratePlatform(in defaults: UserDefaults) {
        if let old = defaults.string(forKey: "set.platform"),
           old != platform(old).rawValue {
            defaults.set(platform(old).rawValue, forKey: "set.platform")
        }
    }
}

enum AccentContrast {
    static let defaultHex = "A87AFF"
    static func normalized(_ raw: String) -> String {
        var hex = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, hex.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }) else { return defaultHex }
        return hex.uppercased()
    }

    static func luminance(_ hex: String) -> Double {
        let value = UInt32(normalized(hex), radix: 16) ?? 0xA87AFF
        func linear(_ byte: UInt32) -> Double {
            let channel = Double(byte) / 255
            return channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        let r = linear((value >> 16) & 255)
        let g = linear((value >> 8) & 255)
        let b = linear(value & 255)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    /// Choose the stronger of black and white for an opaque accent fill.
    static func usesDarkText(_ hex: String) -> Bool {
        let l = luminance(hex)
        return (l + 0.05) / 0.05 >= 1.05 / (l + 0.05)
    }
}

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

/// Geometry for the home dashboard; the available detail pane, not the
/// physical display, controls columns and margins.
struct DesktopHomeLayout {
    static let maxPageWidth: Double = 1320
    static let posterGap: Double = 14
    static let historyGap: Double = 12

    let pageWidth: Double
    let inset: Double
    let contentWidth: Double

    init(viewport: Double) {
        let w = viewport.isFinite ? min(max(viewport, 1), Self.maxPageWidth) : 900
        pageWidth = w
        inset = min(w / 4, w >= 800 ? 24 : (w >= 480 ? 18 : 12))
        contentWidth = max(1, w - 2 * inset)
    }

    var posterColumns: Int {
        max(1, min(7, Int((contentWidth + Self.posterGap) / (138 + Self.posterGap))))
    }
    var posterWidth: Double {
        (contentWidth - Double(posterColumns - 1) * Self.posterGap) / Double(posterColumns)
    }
    var historyColumns: Int {
        max(1, min(3, Int((contentWidth + Self.historyGap) / (300 + Self.historyGap))))
    }
    var splitFeatured: Bool { contentWidth >= 780 }
    var splitRankings: Bool { contentWidth >= 860 }

    static func resumeFraction(completed: Double, total: Double) -> Double? {
        guard completed.isFinite, completed >= 0, total.isFinite, total > 0 else { return nil }
        return min(completed / total, 1)
    }

    static func displayPage(index: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        return min(max(index, 0), count - 1) + 1
    }
}

/// Desktop preferences are available independently of the currently selected
/// content platform. Search navigates to matching categories, not hidden rows.
enum DesktopSettingsSection: String, CaseIterable, Identifiable {
    case general, appearance, manga, novel, playback, downloads, account, backup, advanced
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return "Основные"
        case .appearance: return "Оформление"
        case .manga: return "Манга и манхва"
        case .novel: return "Ранобэ"
        case .playback: return "Аниме-плеер"
        case .downloads: return "Загрузки"
        case .account: return "Аккаунт и профиль"
        case .backup: return "Данные и копии"
        case .advanced: return "Дополнительно"
        }
    }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "paintpalette"
        case .manga: return "book.pages"
        case .novel: return "text.book.closed"
        case .playback: return "play.rectangle"
        case .downloads: return "arrow.down.circle"
        case .account: return "person.crop.circle"
        case .backup: return "externaldrive"
        case .advanced: return "wrench.and.screwdriver"
        }
    }
    private var keywords: String {
        switch self {
        case .general: return "платформа экран сон отклик 18+ haptics"
        case .appearance: return "тема цвет акцент темная светлая"
        case .manga: return "читалка разворот переплет переплёт зазор лента ширина масштаб сканы качество авто листание страницы"
        case .novel: return "читалка текст шрифт размер колонка интервал тема поля"
        case .playback: return "fullscreen полноэкранный экран видео плеер avkit kodik управление таймер скрытие серия озвучка"
        case .downloads: return "скачанное офлайн offline диск место лимит wifi"
        case .account: return "аватар шапка вход выход статистика активность"
        case .backup: return "кэш cache резервная копия бэкап импорт экспорт сброс история избранное"
        case .advanced: return "сеть запросы диагностика разработчик лог журнал api версия"
        }
    }
    static func matching(_ raw: String) -> [Self] {
        let terms = raw.split(whereSeparator: \.isWhitespace)
        return allCases.filter { section in
            let haystack = section.title + " " + section.keywords
            return terms.allSatisfy {
                haystack.range(of: String($0), options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
    }
    static func usesSidebar(width: Double) -> Bool { width.isFinite && width >= 760 }
}

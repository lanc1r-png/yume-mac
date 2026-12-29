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

// MARK: - Навигация между вкладками
@MainActor
final class AppRouter: ObservableObject {
    static let shared = AppRouter()
    @Published var tab = UserDefaults.standard.integer(forKey: "debug.tab")
    @Published var pendingQuery: String?
    @Published private(set) var catalogRequestID = 0
    @Published var pendingSort: CatalogFilter.SortOption?
    @Published var pendingGenres: Set<Int>?
    @Published var pendingTags: Set<Int>?
    @Published var toast: String?
    /// Тайтл, который нужно открыть сразу (например, экранизация с другого сайта).
    @Published var pendingTitle: Anime?
    @Published var pendingSearchTitle: SearchTitleDestination?
    /// Избранное с фильтром: статус («Читаю»…) или своя папка сайта («Любимые»…)
    @Published var pendingFavStatus: ListStatus?
    @Published private(set) var favoritesRequestID = 0
    @Published var pendingFavFolder: Int?

    func openSearchTitle(site: LibSite, anime: Anime) {
        pendingQuery = nil; pendingSort = nil; pendingGenres = nil; pendingTags = nil
        UserDefaults.standard.set(site.key, forKey: "set.platform")
        pendingSearchTitle = SearchTitleDestination(site: site, anime: anime)
        tab = MacRoute.catalog.rawValue
    }

    func openFavorites(status: ListStatus? = nil, folder: Int? = nil) {
        pendingFavStatus = status
        pendingFavFolder = folder
        tab = 2
        favoritesRequestID &+= 1
    }

    /// Каталог с одним выбранным жанром или тегом (по нажатию на него на странице тайтла).
    func openCatalog(genre: Int? = nil, tag: Int? = nil) {
        pendingQuery = ""
        pendingSort = .views
        pendingGenres = genre.map { [$0] } ?? []
        pendingTags = tag.map { [$0] } ?? []
        tab = 1
        catalogRequestID &+= 1
    }

    func openCatalog(query: String = "", sort: CatalogFilter.SortOption? = nil) {
        pendingQuery = query
        pendingSort = sort ?? .views
        pendingGenres = nil
        pendingTags = nil
        tab = 1
        catalogRequestID &+= 1
    }
}

struct SearchTitleDestination: Identifiable {
    let id = UUID()
    let site: LibSite
    let anime: Anime
}

// MARK: - История просмотра («Продолжить смотреть»)
struct HistoryItem: Codable, Identifiable {
    let anime: Anime
    var episodeID: Int
    var episodeTitle: String
    var updated: Date
    var id: Int { anime.id }
}

@MainActor
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore(key: "history.v1")
    static let novels = HistoryStore(key: "history.novels.v1")
    static let manga = HistoryStore(key: "history.manga.v1")
    static let hentai = HistoryStore(key: "history.hentai.v1")
    static var current: HistoryStore { forSite(LibSite.current) }
    static func forSite(_ site: LibSite) -> HistoryStore {
        if site.isHentai { return hentai }
        return site.isManga ? manga : (site.isRanobe ? novels : shared)
    }
    @Published private(set) var items: [HistoryItem] = []
    private let key: String

    init(key: String) {
        self.key = key
        if let d = UserDefaults.standard.data(forKey: key),
           let v = try? JSONDecoder().decode([HistoryItem].self, from: d) {
            items = v
        }
    }

    func recordChapter(anime: Anime, chapterID: Int, title: String, site: LibSite = LibSite.current) {
        FavMetaStore.shared.markSeen(anime, site: site)
        items.removeAll { $0.anime.id == anime.id }
        items.insert(HistoryItem(anime: anime, episodeID: chapterID, episodeTitle: title, updated: Date()), at: 0)
        if key == "history.hentai.v1", items.count > 30 { items = Array(items.prefix(30)) }
        save()
    }

    func record(anime: Anime, episode: EpisodeShort) {
        FavMetaStore.shared.markSeen(anime)
        items.removeAll { $0.anime.id == anime.id }
        items.insert(HistoryItem(anime: anime, episodeID: episode.id,
                                 episodeTitle: episode.title, updated: Date()), at: 0)
        if key == "history.hentai.v1", items.count > 30 { items = Array(items.prefix(30)) }
        save()
    }

    /// Apply confirmed remote resume metadata without recording a local visit
    /// or marking a chapter seen. New items never evict existing history.
    func importContinuity(_ incoming: [HistoryItem]) {
        var next = items
        for item in incoming {
            if let existing = next.first(where: { $0.anime.id == item.anime.id }), existing.updated > item.updated { continue }
            next.removeAll { $0.anime.id == item.anime.id }
            next.append(item)
        }
        next.sort { $0.updated == $1.updated ? $0.anime.id < $1.anime.id : $0.updated > $1.updated }
        items = next
        if key == "history.hentai.v1", items.count > 30 { items = Array(items.prefix(30)) }
        save()
    }

    func remove(_ animeID: Int) {
        items.removeAll { $0.anime.id == animeID }
        if key == "history.hentai.v1", items.count > 30 { items = Array(items.prefix(30)) }
        save()
    }

    func clear() {
        items = []
        if key == "history.hentai.v1", items.count > 30 { items = Array(items.prefix(30)) }
        save()
    }

    private func save() {
        if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: key) }
    }
}

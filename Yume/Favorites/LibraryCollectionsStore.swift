import SwiftUI
import YumeCore

@MainActor
final class LibraryCollectionsStore: ObservableObject {
    static let shared = LibraryCollectionsStore()
    @Published private(set) var snapshot = LibrarySnapshot()
    @Published private(set) var error: String?
    // Matches the iOS backup key. Existing favorites, site folders and status keys are untouched.
    private let key = "fav.library.v2"

    init() {
        if let data = UserDefaults.standard.data(forKey: key) {
            do {
                let decoded = try JSONDecoder().decode(LibrarySnapshot.self, from: data)
                if Set(decoded.collections.map(\.id)).count == decoded.collections.count { snapshot = decoded }
                else { error = "Повторяющиеся идентификаторы коллекций. Исходные данные сохранены." }
            } catch { self.error = "Не удалось прочитать локальные коллекции. Исходные данные не перезаписываются." }
        } else if UserDefaults.standard.object(forKey: key) != nil {
            error = "Неизвестный формат локальных коллекций. Исходные данные сохранены."
        }
    }

    @discardableResult private func persist(_ value: LibrarySnapshot) -> Bool {
        guard error == nil else { return false }
        guard value != snapshot else { return true }
        do {
            let data = try JSONEncoder().encode(value)
            UserDefaults.standard.set(data, forKey: key)
            snapshot = value
            EcosystemSync.shared.libraryChanged()
            return true
        } catch { self.error = "Не удалось сохранить коллекции."; return false }
    }

    func collections(site: LibSite) -> [LibraryCollection] {
        snapshot.collections.filter { $0.site == site.key }
    }

    @discardableResult func upsert(_ value: LibraryCollection) -> Bool {
        guard LibraryCollectionPolicy.sites.contains(value.site) else { return false }
        var collection = value
        collection.name = LibraryCollectionPolicy.name(value.name)
        guard !collection.name.isEmpty else { return false }
        if var rule = collection.rule {
            guard CatalogFilterPolicy.valid(from: rule.yearFrom, to: rule.yearTo),
                  (0...10).contains(rule.minimumRating) else { return false }
            rule.query = rule.query.trimmingCharacters(in: .whitespacesAndNewlines)
            rule.genre = rule.genre.trimmingCharacters(in: .whitespacesAndNewlines)
            rule.tag = rule.tag.trimmingCharacters(in: .whitespacesAndNewlines)
            rule.personalTag = rule.personalTag.trimmingCharacters(in: .whitespacesAndNewlines)
            collection.rule = rule
        }
        var updated = snapshot
        if let i = updated.collections.firstIndex(where: { $0.id == collection.id }) {
            guard updated.collections[i].site == collection.site else { return false }
            updated.collections[i] = collection
        } else { updated.collections.append(collection) }
        return persist(updated)
    }

    func remove(_ id: UUID, site: LibSite) {
        var updated = snapshot
        updated.collections.removeAll { $0.id == id && $0.site == site.key }
        persist(updated)
    }

    @discardableResult func membership(_ id: UUID, titles: Set<Int>, add: Bool, site: LibSite) -> Bool {
        guard var collection = collections(site: site).first(where: { $0.id == id && $0.rule == nil }) else { return false }
        let valid = titles.filter { $0 > 0 }
        if add { collection.members.formUnion(valid) }
        else { collection.members.subtract(valid) }
        return upsert(collection)
    }

    func personal(_ id: Int, site: LibSite) -> LibraryPersonal {
        snapshot.personal[LibrarySnapshot.key(site: site.key, title: id)] ?? LibraryPersonal()
    }

    private func clean(_ raw: LibraryPersonal) -> LibraryPersonal {
        var value = raw
        value.tags = LibraryCollectionPolicy.normalizedTags(raw.tags.joined(separator: ","))
        if let rating = value.rating, !(1...10).contains(rating) { value.rating = nil }
        return value
    }

    /// Single snapshot write for title tags, rating and manual membership selections.
    /// No smart collection membership or other platform data is changed.
    @discardableResult func saveTitle(_ raw: LibraryPersonal, anime: Anime, site: LibSite, memberships: Set<UUID>) -> Bool {
        guard anime.id > 0 else { return false }
        var updated = snapshot
        let key = LibrarySnapshot.key(site: site.key, title: anime.id)
        let value = clean(raw)
        if value == LibraryPersonal() { updated.personal.removeValue(forKey: key) }
        else { updated.personal[key] = value }
        var added = false
        for i in updated.collections.indices where updated.collections[i].site == site.key && updated.collections[i].rule == nil {
            if memberships.contains(updated.collections[i].id) {
                updated.collections[i].members.insert(anime.id)
                added = true
            } else { updated.collections[i].members.remove(anime.id) }
        }
        guard persist(updated) else { return false }
        if added { FavoritesStore.store(for: site).addIfNeeded(anime) }
        return true
    }

    @discardableResult func setRecommendationHidden(_ id: Int, site: LibSite, hidden: Bool) -> Bool {
        guard id > 0, !site.isHentai else { return false }
        var updated = snapshot
        let key = LibrarySnapshot.key(site: site.key, title: id)
        var value = updated.personal[key] ?? LibraryPersonal()
        value.hiddenFromRecommendations = hidden
        if value == LibraryPersonal() { updated.personal.removeValue(forKey: key) }
        else { updated.personal[key] = value }
        return persist(updated)
    }

    func addTag(_ tag: String, titles: Set<Int>, site: LibSite) {
        let tags = LibraryCollectionPolicy.normalizedTags(tag)
        guard !tags.isEmpty else { return }
        var updated = snapshot
        for id in titles where id > 0 {
            let key = LibrarySnapshot.key(site: site.key, title: id)
            var p = updated.personal[key] ?? LibraryPersonal()
            p.tags = LibraryCollectionPolicy.normalizedTags((p.tags + tags).joined(separator: ","))
            updated.personal[key] = p
        }
        persist(updated)
    }

    func facts(_ anime: Anime, site: LibSite, lastOpened: Date?, meta: FavMetaStore, read: ReadStore,
               downloaded: Bool) -> LibraryFacts {
        let p = personal(anime.id, site: site)
        let m = meta.items["\(site.key)-\(anime.id)"]
        let count = LibraryCollectionPolicy.readKey(site: site.key, title: anime.id)
            .flatMap { read.read[String($0)]?.count } ?? 0
        let total = m?.count ?? 0
        let progress: Double? = total > 0 && site.isBook && count > 0 ? min(1, Double(count) / Double(total)) : nil
        return LibraryFacts(title: ([anime.displayTitle, anime.name, anime.engName].compactMap { $0 } + (anime.otherNames ?? [])).joined(separator: " "),
                            genres: anime.genres?.map(\.title) ?? [], tags: anime.tags?.map(\.title) ?? [],
                            personalTags: p.tags, status: m?.status, year: CatalogFilterPolicy.releaseYear(anime.releaseDateString),
                            rating: p.rating, offline: downloaded,
                            hasNew: (m?.count ?? 0) > (m?.seen ?? m?.count ?? 0),
                            rereading: p.rereading, lastOpened: lastOpened, readingProgress: progress)
    }

    func downloadedIDs(site: LibSite, titles: [Anime]) -> Set<Int> {
        guard site.isBook else { return [] }
        let offline = site.isManga ? OfflineStore.manga : OfflineStore.shared
        let otherSite = site.isHentai ? LibSite.manga : LibSite.hentai
        let otherHistory: HistoryStore = site.isHentai ? .manga : .hentai
        let otherTitles = site.isManga ? FavoritesStore.store(for: otherSite).items + otherHistory.items.map(\.anime)
            + QuickAccessStore.shared.items.filter { $0.site == otherSite.key }.map(\.anime) : []
        let competing = Dictionary(grouping: otherTitles, by: \.id)
        var verified = Set<Int>()
        for anime in titles {
            guard let entry = offline.entries[anime.id], offline.accepts(anime, site: site) else { continue }
            let rival = competing[anime.id]?.first { $0.slugUrl == entry.novel.slugUrl }?.slugUrl
            guard entry.sourceSite == site.key || LibraryCollectionPolicy.ownsOffline(site: site.key, siteID: Int(site.id) ?? -1,
                    otherSiteID: site.isManga ? Int(otherSite.id) : nil, storedSiteIDs: entry.novel.siteIDs,
                    storedSlug: entry.novel.slugUrl, knownSlug: anime.slugUrl, competingSlug: rival) else { continue }
            if entry.files.keys.contains(where: { offline.isDownloaded(anime.id, $0) }) { verified.insert(anime.id) }
        }
        return verified
    }
    func importEcosystem(_ next: LibrarySnapshot) throws {
        guard error == nil, Set(next.collections.map(\.id)).count == next.collections.count else {
            throw ContinuityError.storageUnavailable
        }
        guard next != snapshot else { return }
        let bytes = try JSONEncoder().encode(next)
        UserDefaults.standard.set(bytes, forKey: key)
        snapshot = next
    }

}

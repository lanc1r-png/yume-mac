import Foundation
import YumeCore

@MainActor
enum EcosystemLibraryBridge {
    private static let storeKeys = ["favorites.v1", "favorites.manga.v1", "favorites.novels.v1",
                                    "fav.library.v2", "favmeta.v1", "bookmarks.v1", "read.v1", "readlast.v1"]

    private static func nativeSite(_ site: ContinuitySite) -> LibSite {
        switch site { case .anime: return .anime; case .manga: return .manga; case .ranobe: return .ranobe }
    }
    private static func numeric(_ id: Int) -> Bool { (1...499_999_999).contains(id) }
    private static func label(_ text: String, fallback: String) -> String {
        let cleaned = text.components(separatedBy: .controlCharacters).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let clipped = String(cleaned.prefix(120))
        return clipped.isEmpty ? fallback : clipped
    }
    private static func cast<A: Encodable, B: Decodable>(_ value: A, as: B.Type) throws -> B {
        try JSONDecoder().decode(B.self, from: JSONEncoder().encode(value))
    }
    private static func verify<T: Decodable>(_ key: String, as type: T.Type) throws {
        let d = UserDefaults.standard
        guard d.object(forKey: key) != nil else { return }
        guard let data = d.data(forKey: key), (try? JSONDecoder().decode(type, from: data)) != nil else {
            throw ContinuityError.storageUnavailable
        }
    }
    private static func check() throws {
        _ = try ContinuityBridge.scope()
        for key in storeKeys.prefix(3) { try verify(key, as: [Anime].self) }
        try verify("fav.library.v2", as: LibrarySnapshot.self)
        try verify("favmeta.v1", as: [String: FavMeta].self)
        try verify("bookmarks.v1", as: [Bookmark].self)
        try verify("read.v1", as: [String: Set<Int>].self)
        try verify("readlast.v1", as: [String: Int].self)
        guard LibraryCollectionsStore.shared.error == nil else { throw ContinuityError.storageUnavailable }
    }
    private static func bookmarkSite(_ key: Int) -> (ContinuitySite, Int)? {
        if numeric(key) { return (.ranobe, key) }
        if key < 0, key > -500_000_000 { return (.manga, -key) }
        return nil
    }
    private static func key(_ site: ContinuitySite, _ kind: LibrarySyncKind, _ id: String) -> LibrarySyncKey {
        .init(site: site, kind: kind, identifier: id)
    }
    static func snapshot() throws -> [LibrarySyncKey: LibrarySyncValue] {
        try check()
        var values: [LibrarySyncKey: LibrarySyncValue] = [:]
        func put(_ key: LibrarySyncKey, _ value: LibrarySyncValue) throws {
            guard values[key] == nil, LibrarySyncRecord(key: key, updated: Date(), value: value).valid(at: Date()) else {
                throw ContinuityError.invalidDocument
            }
            values[key] = value
        }
        for site in ContinuitySite.allCases {
            for a in FavoritesStore.store(for: nativeSite(site)).items {
                let slug = a.slugUrl.flatMap { ContinuityRecord.safeSlug($0) ? $0 : nil }
                try put(key(site, .favorite, String(a.id)), .favorite(.init(name: label(a.displayTitle, fallback: "Тайтл"), slug: slug)))
            }
        }
        let library = LibraryCollectionsStore.shared.snapshot
        guard Set(library.collections.map(\.id)).count == library.collections.count else { throw ContinuityError.invalidDocument }
        for c in library.collections {
            guard let site = ContinuitySite(rawValue: c.site) else { continue }
            let wire = try cast(c, as: LibraryWireCollection.self)
            try put(key(site, .collection, c.id.uuidString), .collection(wire))
        }
        for (raw, personal) in library.personal {
            let parts = raw.split(separator: ":", maxSplits: 1)
            guard let first = parts.first, let site = ContinuitySite(rawValue: String(first)) else { continue }
            guard parts.count == 2, let id = Int(parts[1]), numeric(id) else { throw ContinuityError.invalidDocument }
            try put(key(site, .personal, String(id)), .personal(try cast(personal, as: LibraryWirePersonal.self)))
        }
        for (raw, meta) in FavMetaStore.shared.items {
            let parts = raw.split(separator: "-", maxSplits: 1)
            guard let first = parts.first, let site = ContinuitySite(rawValue: String(first)), let status = meta.status else { continue }
            guard parts.count == 2, let id = Int(parts[1]), numeric(id), ListStatus(rawValue: status) != nil else { throw ContinuityError.invalidDocument }
            try put(key(site, .status, String(id)), .status(status))
        }
        for b in BookmarkStore.shared.items {
            guard let (site, id) = bookmarkSite(b.titleKey) else { continue }
            guard b.isText == (site == .ranobe) else { throw ContinuityError.invalidDocument }
            let value = LibraryWireBookmark(titleID: id, chapterID: b.chapterID,
                chapterLabel: label(b.chapterLabel, fallback: "Глава"), position: b.position, note: b.note,
                created: b.created, fraction: site == .manga ? b.mangaFraction : nil, sourcePage: site == .manga ? b.mangaSourcePage : nil)
            try put(key(site, .bookmark, b.id.uuidString), .bookmark(value))
        }
        for (raw, chapters) in ReadStore.shared.read {
            guard let n = Int(raw), let (site, id) = bookmarkSite(n), !chapters.isEmpty else { continue }
            try put(key(site, .readHistory, String(id)), .readHistory(chapters))
        }
        return values
    }
    private static func checkpoint() throws {
        #if os(iOS)
        FavMetaStore.shared.flush()
        #endif
        let d = UserDefaults.standard
        var values: [String: Data] = [:]
        for key in storeKeys { if let bytes = d.data(forKey: key) { values[key] = bytes } }
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw ContinuityError.storageUnavailable
        }
        let folder = base.appendingPathComponent("YumeContinuity", isDirectory: true)
        let data = try PropertyListSerialization.data(fromPropertyList: ["app": "Yume", "version": 1, "date": Date(), "defaults": values],
                                                      format: .binary, options: 0)
        guard data.count <= 32 * 1024 * 1024 else { throw ContinuityError.tooLarge }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent("Last-before-library-sync.plist"), options: .atomic)
    }

    /// The adapters touch only local stores. No provider list mutation, no activity increment.
    static func apply(_ records: [LibrarySyncRecord]) throws {
        guard !records.isEmpty else { return }
        try check()
        var favorites: [ContinuitySite: [(Int, Anime?)]] = [:]
        var snapshot = LibraryCollectionsStore.shared.snapshot
        var statuses: [(String, String?)] = []
        var bookmarks: [(UUID, Bookmark?)] = []
        var readHistory: [(Int, Set<Int>?)] = []
        let now = Date()
        for row in records {
            guard row.valid(at: now) else { throw ContinuityError.invalidDocument }
            let k = row.key
            switch k.kind {
            case .favorite:
                guard let id = k.titleID else { throw ContinuityError.invalidDocument }
                if case .favorite(let x)? = row.value {
                    var json: [String: Any] = ["id": id, "name": x.name]
                    if let slug = x.slug { json["slug_url"] = slug }
                    let a = try JSONDecoder().decode(Anime.self, from: JSONSerialization.data(withJSONObject: json))
                    favorites[k.site, default: []].append((id, a))
                } else { favorites[k.site, default: []].append((id, nil)) }
            case .collection:
                guard let id = k.uuid else { throw ContinuityError.invalidDocument }
                if let existing = snapshot.collections.first(where: { $0.id == id }), existing.site != k.site.rawValue {
                    throw ContinuityError.invalidDocument
                }
                if case .collection(let x)? = row.value {
                    let c = try cast(x, as: LibraryCollection.self)
                    if let index = snapshot.collections.firstIndex(where: { $0.id == id }) { snapshot.collections[index] = c }
                    else { snapshot.collections.append(c) }
                } else { snapshot.collections.removeAll { $0.id == id && $0.site == k.site.rawValue } }
            case .personal:
                guard let id = k.titleID else { throw ContinuityError.invalidDocument }
                let name = LibrarySnapshot.key(site: k.site.rawValue, title: id)
                if case .personal(let x)? = row.value { snapshot.personal[name] = try cast(x, as: LibraryPersonal.self) }
                else { snapshot.personal.removeValue(forKey: name) }
            case .status:
                guard let id = k.titleID else { throw ContinuityError.invalidDocument }
                let name = "\(k.site.rawValue)-\(id)"
                if case .status(let status)? = row.value { statuses.append((name, status)) }
                else { statuses.append((name, nil)) }
            case .readHistory:
                guard let id = k.titleID, k.site != .anime else { throw ContinuityError.invalidDocument }
                let native = k.site == .manga ? -id : id
                if case .readHistory(let ids)? = row.value { readHistory.append((native, ids)) }
                else { readHistory.append((native, nil)) }
            case .bookmark:
                guard let id = k.uuid else { throw ContinuityError.invalidDocument }
                let old = BookmarkStore.shared.items.first(where: { $0.id == id })
                if let old, bookmarkSite(old.titleKey)?.0 != k.site { throw ContinuityError.invalidDocument }
                if case .bookmark(let x)? = row.value {
                    let titleKey = k.site == .manga ? -x.titleID : x.titleID
                    if let old, old.titleKey != titleKey { throw ContinuityError.invalidDocument }
                    let b = Bookmark(id: id, titleKey: titleKey, chapterID: x.chapterID, chapterLabel: x.chapterLabel,
                                     position: x.position, isText: k.site == .ranobe, snippet: old?.snippet ?? "",
                                     note: x.note, created: x.created, mangaFraction: x.fraction, mangaSourcePage: x.sourcePage)
                    bookmarks.append((id, b))
                } else { bookmarks.append((id, nil)) }
            }
        }
        try checkpoint()
        for (site, updates) in favorites { try FavoritesStore.store(for: nativeSite(site)).importEcosystem(updates) }
        try LibraryCollectionsStore.shared.importEcosystem(snapshot)
        try FavMetaStore.shared.importEcosystem(statuses)
        try BookmarkStore.shared.importEcosystem(bookmarks)
        try ReadStore.shared.importEcosystem(readHistory)
    }
}

import Foundation

struct LibraryRule: Codable, Equatable {
    var query = ""
    var genre = ""
    var tag = ""
    var personalTag = ""
    var status = ""
    var yearFrom: Int? = nil
    var yearTo: Int? = nil
    var minimumRating = 0
    var offlineOnly = false
    var newOnly = false
    var rereadOnly = false

    func matches(_ item: LibraryFacts) -> Bool {
        func contains(_ value: String, _ term: String) -> Bool {
            term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            value.localizedStandardContains(term.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard contains(item.title, query),
              genre.isEmpty || item.genres.contains(where: { contains($0, genre) }),
              tag.isEmpty || item.tags.contains(where: { contains($0, tag) }),
              personalTag.isEmpty || item.personalTags.contains(where: { contains($0, personalTag) }),
              status.isEmpty || status == item.status,
              minimumRating == 0 || (item.rating ?? 0) >= minimumRating,
              !offlineOnly || item.offline,
              !newOnly || item.hasNew,
              !rereadOnly || item.rereading else { return false }
        if let yearFrom, (item.year ?? Int.min) < yearFrom { return false }
        if let yearTo, (item.year ?? Int.max) > yearTo { return false }
        return true
    }
}

struct LibraryFacts {
    var title: String
    var genres: [String] = []
    var tags: [String] = []
    var personalTags: [String] = []
    var status: String? = nil
    var year: Int? = nil
    var rating: Int? = nil
    var offline = false
    var hasNew = false
    var rereading = false
    var lastOpened: Date? = nil
    var readingProgress: Double? = nil
}

enum LibraryPreset: String, CaseIterable, Identifiable {
    case new, resume, nearEnd, offline, reread
    var id: String { rawValue }
    func matches(_ item: LibraryFacts, now: Date = Date()) -> Bool {
        switch self {
        case .new: return item.hasNew
        case .resume:
            guard item.status == "active", let d = item.lastOpened else { return false }
            return now.timeIntervalSince(d) >= 30 * 24 * 3600
        case .nearEnd:
            guard item.status == "active", let p = item.readingProgress else { return false }
            return p >= 0.8 && p < 1
        case .offline: return item.offline
        case .reread: return item.rereading
        }
    }
}

struct LibraryCollection: Identifiable, Codable, Equatable {
    var id = UUID()
    var site: String
    var name: String
    var rule: LibraryRule? = nil
    var members: Set<Int> = []
}

struct LibraryPersonal: Codable, Equatable {
    var tags: [String] = []
    var rating: Int? = nil
    var rereading = false
    var hiddenFromRecommendations = false
}

struct LibrarySnapshot: Codable, Equatable {
    var collections: [LibraryCollection] = []
    var personal: [String: LibraryPersonal] = [:]
    static func key(site: String, title: Int) -> String { "\(site):\(title)" }
}

enum LibraryCollectionPolicy {
    static let sites = ["anime", "manga", "ranobe", "hentai"]
    static func name(_ raw: String) -> String {
        String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
    }
    static func readKey(site: String, title: Int) -> Int? {
        guard title > 0 else { return nil }
        switch site {
        case "ranobe": return title
        case "manga": return title <= 500_000_000 ? -title : nil
        case "hentai": return title <= Int.max - 500_000_000 ? -(title + 500_000_000) : nil
        default: return nil
        }
    }

    /// The pre-v2 Mac manga and Hentai stores share a directory. Numeric ID alone is insufficient.
    static func ownsOffline(site: String, siteID: Int, otherSiteID: Int?,
                            storedSiteIDs: [Int]?, storedSlug: String?, knownSlug: String?, competingSlug: String?) -> Bool {
        guard site != "anime" else { return false }
        if let ids = storedSiteIDs {
            return ids.contains(siteID) && !(otherSiteID.map { ids.contains($0) } ?? false)
        }
        if site == "ranobe" { return true }
        guard let storedSlug, !storedSlug.isEmpty else { return false }
        return storedSlug == knownSlug && storedSlug != competingSlug
    }

    static func normalizedTags(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(separator: ",").compactMap {
            let trimmed = String($0).trimmingCharacters(in: .whitespacesAndNewlines)
            let tag = String(trimmed.prefix(50))
            guard !tag.isEmpty, seen.insert(tag.lowercased()).inserted else { return nil }
            return tag
        }
    }
}

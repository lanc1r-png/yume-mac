import Foundation

@main
struct LibraryCollectionPolicyTests {
    static func main() throws {
        var rule = LibraryRule()
        rule.genre = "Фэнтези"
        rule.yearFrom = 2015
        rule.yearTo = 2026
        rule.personalTag = "Любимое"
        rule.status = "active"
        rule.minimumRating = 8
        var item = LibraryFacts(title: "Название", genres: ["Темное фэнтези"], personalTags: ["Любимое"], status: "active", year: 2020, rating: 9)
        precondition(rule.matches(item))
        item.year = nil
        precondition(!rule.matches(item))
        item.year = 2020; item.rating = nil
        precondition(!rule.matches(item))
        item.rating = 10
        rule.offlineOnly = true
        precondition(!rule.matches(item))
        item.offline = true
        precondition(rule.matches(item))
        let now = Date()
        item.lastOpened = now.addingTimeInterval(-31 * 86400)
        precondition(LibraryPreset.resume.matches(item, now: now))
        item.readingProgress = 0.9
        precondition(LibraryPreset.nearEnd.matches(item))
        precondition(LibraryPreset.offline.matches(item))
        item.readingProgress = nil
        precondition(!LibraryPreset.nearEnd.matches(item))
        precondition(LibrarySnapshot.key(site: "manga", title: 1) != LibrarySnapshot.key(site: "anime", title: 1))
        precondition(LibraryCollectionPolicy.normalizedTags(" A, a, Б, ,") == ["A", "Б"])
        let collection = LibraryCollection(site: "manga", name: "Фэнтези", rule: rule, members: [1,2])
        let snapshot = LibrarySnapshot(collections: [collection])
        let decoded = try JSONDecoder().decode(LibrarySnapshot.self, from: JSONEncoder().encode(snapshot))
        precondition(decoded == snapshot)
        precondition(LibraryCollectionPolicy.readKey(site: "manga", title: 23) == -23)
        precondition(LibraryCollectionPolicy.readKey(site: "hentai", title: 23) == -500_000_023)
        precondition(LibraryCollectionPolicy.readKey(site: "ranobe", title: 23) == 23)
        precondition(LibraryCollectionPolicy.readKey(site: "anime", title: 23) == nil)
        precondition(LibraryCollectionPolicy.readKey(site: "hentai", title: Int.max) == nil)
        precondition(LibraryCollectionPolicy.name("  Тест  ") == "Тест")
        precondition(LibraryCollectionPolicy.normalizedTags(String(repeating: "a", count: 51) + "," + String(repeating: "a", count: 50)) == [String(repeating: "a", count: 50)])
        let policy = LibraryCollectionPolicy.self
        precondition(policy.ownsOffline(site: "manga", siteID: 1, otherSiteID: 4, storedSiteIDs: [1], storedSlug: nil, knownSlug: nil, competingSlug: nil))
        precondition(!policy.ownsOffline(site: "manga", siteID: 1, otherSiteID: 4, storedSiteIDs: [1, 4], storedSlug: "same", knownSlug: "same", competingSlug: nil))
        precondition(!policy.ownsOffline(site: "manga", siteID: 1, otherSiteID: 4, storedSiteIDs: nil, storedSlug: "same", knownSlug: "same", competingSlug: "same"))
        precondition(policy.ownsOffline(site: "hentai", siteID: 4, otherSiteID: 1, storedSiteIDs: nil, storedSlug: "known", knownSlug: "known", competingSlug: nil))
        print("Library collection policy tests passed")
    }
}

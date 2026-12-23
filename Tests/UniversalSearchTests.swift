import Foundation

@main
struct UniversalSearchTests {
    static func main() {
        let p = UniversalSearchPolicy.self
        precondition(p.normalize("  Ёжик — НАРУТО! ") == "ежик наруто")
        precondition(p.distance("нрауто", "наруто", limit: 1) == 1)
        precondition(p.best(query: "нрауто", texts: ["Наруто"]) >= 40)
        precondition(p.keyboardVariant("yfhenj") == "наруто")
        precondition(p.best(query: "yfhenj", texts: ["Наруто"]) > 70)
        precondition(p.best(query: "Naruto", texts: ["Наруто"]) > 70)
        precondition(p.best(query: "Наруто", texts: ["Наруто"]) > p.best(query: "Наруто", texts: ["Наруто: Ураганные хроники"]))
        precondition(p.best(query: "Наруто", texts: ["Механика"]) == 0)
        precondition(p.fallback("Нрауто", localSuggestion: "Наруто") == "Наруто")
        precondition(p.key(site: "anime", id: 12) != p.key(site: "manga", id: 12))
        precondition(p.platform("kino") == "anime")
        precondition(p.platform("hentai") == "hentai")
        precondition(!p.publicSites.contains("hentai"))
        precondition(p.noteIdentity(23)?.site == "ranobe")
        precondition(p.noteIdentity(-23)?.site == "manga")
        precondition(p.noteIdentity(-500_000_023)?.id == 23)
        precondition(p.noteIdentity(Int.min) == nil)
        print("Universal search tests passed")
    }
}

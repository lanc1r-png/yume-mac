import Foundation

enum UniversalSearchPolicy {
    static let publicSites = ["anime", "manga", "ranobe"]
    static let sites = publicSites + ["hentai"]

    static func platform(_ stored: String?) -> String {
        guard let stored, sites.contains(stored) else { return "anime" }
        return stored
    }

    static func normalize(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "ru_RU"))
            .lowercased().replacingOccurrences(of: "ё", with: "е")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func keyboardVariant(_ value: String) -> String? {
        let latin = Array("qwertyuiop[]asdfghjkl;'zxcvbnm,.")
        let russian = Array("йцукенгшщзхъфывапролджэячсмитьбю")
        let lower = value.lowercased()
        let latinCount = lower.filter { latin.contains($0) && $0.isLetter }.count
        let russianCount = lower.filter { russian.contains($0) && $0.isLetter }.count
        guard max(latinCount, russianCount) >= 3, min(latinCount, russianCount) == 0 else { return nil }
        let from = latinCount > 0 ? latin : russian
        let to = latinCount > 0 ? russian : latin
        return String(lower.map { ch in
            guard let index = from.firstIndex(of: ch), to.indices.contains(index) else { return ch }
            return to[index]
        })
    }

    /// Bounded Damerau–Levenshtein, including adjacent transpositions.
    static func distance(_ lhs: String, _ rhs: String, limit: Int) -> Int {
        let a = Array(lhs.prefix(80)), b = Array(rhs.prefix(80))
        guard abs(a.count - b.count) <= limit else { return limit + 1 }
        var previous = Array(0...b.count), before = previous
        for (i, ch) in a.enumerated() {
            var row = [i + 1] + Array(repeating: 0, count: b.count)
            for (j, other) in b.enumerated() {
                row[j+1] = min(row[j] + 1, previous[j+1] + 1, previous[j] + (ch == other ? 0 : 1))
                if i > 0, j > 0, ch == b[j-1], a[i-1] == other {
                    row[j+1] = min(row[j+1], before[j-1] + 1)
                }
            }
            before = previous
            previous = row
        }
        return previous[b.count]
    }

    /// Exact match, substring and all-word matches beat fuzzy suggestions.
    static func score(query: String, text: String) -> Int {
        let q = normalize(query), t = normalize(text)
        guard !q.isEmpty, !t.isEmpty else { return 0 }
        if q == t { return 100 }
        if t.hasPrefix(q) { return 90 }
        if t.contains(q) { return 80 }
        let terms = q.split(separator: " ").map(String.init)
        let words = t.split(separator: " ").prefix(160).map(String.init)
        if terms.allSatisfy({ term in words.contains(where: { $0.hasPrefix(term) }) }) { return 72 }
        guard terms.count <= 12, terms.allSatisfy({ $0.count >= 3 }) else { return 0 }
        let matches = terms.compactMap { term -> Int? in
            let limit = term.count >= 8 ? 2 : term.count >= 4 ? 1 : 0
            let best = words.map { word in
                word.hasPrefix(term) ? 0 : distance(term, word, limit: limit)
            }.min() ?? limit + 1
            return best <= limit ? best : nil
        }
        guard matches.count == terms.count else { return 0 }
        return max(40, 62 - matches.reduce(0, +) * 5)
    }

    static func best(query: String, texts: [String]) -> Int {
        var variants = [query]
        if let keyboard = keyboardVariant(query) { variants.append(keyboard) }
        if let latin = query.applyingTransform(.toLatin, reverse: false), normalize(latin) != normalize(query) { variants.append(latin) }
        return variants.enumerated().map { index, variant in
            texts.map { text in
                let direct = score(query: variant, text: text)
                let transliterated = text.applyingTransform(.toLatin, reverse: false).map { score(query: variant, text: $0) } ?? 0
                return max(0, max(direct, max(0, transliterated - 5)) - (index == 0 ? 0 : 8))
            }.max() ?? 0
        }.max() ?? 0
    }

    /// One conservative server retry: keyboard layout, otherwise a shortened first long word.
    /// No exhaustive query generation or promise that the provider supports fuzzy search.
    static func fallback(_ query: String, localSuggestion: String? = nil) -> String? {
        if let localSuggestion, normalize(localSuggestion) != normalize(query),
           best(query: query, texts: [localSuggestion]) >= 40 { return localSuggestion }
        if let keyboard = keyboardVariant(query), normalize(keyboard) != normalize(query) { return keyboard }
        let q = normalize(query)
        let words = q.split(separator: " ")
        if words.count > 1, let word = words.max(by: { $0.count < $1.count }), word.count >= 4 { return String(word) }
        if q.count >= 5 { return String(q.dropLast(2)) }
        return nil
    }

    static func key(site: String, id: Int) -> String { "\(site):\(id)" }

    static func noteIdentity(_ key: Int) -> (site: String, id: Int)? {
        guard key != Int.min else { return nil }
        if key > 0 { return ("ranobe", key) }
        if key < -500_000_000 { return ("hentai", -key - 500_000_000) }
        if key < 0 { return ("manga", -key) }
        return nil
    }
}

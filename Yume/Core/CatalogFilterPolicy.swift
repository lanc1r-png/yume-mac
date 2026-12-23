import Foundation

/// Catalog-only validation and wire parameters, shared by UI and requests.
enum CatalogFilterPolicy {
    static var maxYear: Int { Calendar.current.component(.year, from: Date()) + 10 }

    static func parseInput(_ text: String) -> Int? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count == 4, value.allSatisfy({ $0.isASCII && $0.isNumber }),
              let year = Int(value), (1800...maxYear).contains(year) else { return nil }
        return year
    }

    static func validInput(from: String, to: String) -> Bool {
        let lower = parseInput(from), upper = parseInput(to)
        return (from.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || lower != nil)
            && (to.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || upper != nil)
            && valid(from: lower, to: upper)
    }

    static func valid(from: Int?, to: Int?) -> Bool {
        if let from, !(1800...maxYear).contains(from) { return false }
        if let to, !(1800...maxYear).contains(to) { return false }
        if let from, let to, from > to { return false }
        return true
    }

    static func yearQuery(from: Int?, to: Int?) -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        if let from { items.append(.init(name: "year_min", value: String(from))) }
        if let to { items.append(.init(name: "year_max", value: String(to))) }
        return items
    }

    static func yearLabel(from: Int?, to: Int?) -> String {
        switch (from, to) {
        case (nil, nil): return "Любой год"
        case let (from?, nil): return "С \(from) г."
        case let (nil, to?): return "До \(to) г."
        case let (from?, to?): return from == to ? String(from) : "\(from)–\(to)"
        }
    }

    static func releaseYear(_ value: String?) -> Int? {
        guard let value,
              let range = value.range(of: #"(?<![0-9])(?:18|19|20|21)[0-9]{2}(?![0-9])"#, options: .regularExpression)
        else { return nil }
        return Int(value[range])
    }

    static func contains(_ year: Int, from: Int?, to: Int?) -> Bool {
        (from.map { year >= $0 } ?? true) && (to.map { year <= $0 } ?? true)
    }

    /// Missing site_ids means the API didn't provide scope; don't guess IDs.
    static func includesSite(_ siteIDs: [Int]?, siteID: Int) -> Bool {
        siteIDs.map { $0.contains(siteID) } ?? true
    }

    struct UnsupportedYearFilter: LocalizedError {
        var errorDescription: String? { "Источник вернул произведения за пределами выбранного периода. Измените фильтр года или попробуйте позже." }
    }
}

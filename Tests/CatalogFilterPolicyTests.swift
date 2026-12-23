import Foundation

@main
struct CatalogFilterPolicyTests {
    static func main() {
        precondition(CatalogFilterPolicy.validInput(from: "", to: ""))
        precondition(CatalogFilterPolicy.validInput(from: "2020", to: "2020"))
        precondition(CatalogFilterPolicy.validInput(from: " 2020 ", to: ""))
        precondition(!CatalogFilterPolicy.validInput(from: "2025", to: "2020"))
        precondition(!CatalogFilterPolicy.validInput(from: "20", to: ""))
        precondition(!CatalogFilterPolicy.validInput(from: "abcd", to: ""))
        precondition(!CatalogFilterPolicy.validInput(from: "", to: "9999"))
        precondition(CatalogFilterPolicy.yearQuery(from: nil, to: nil).isEmpty)
        let q = CatalogFilterPolicy.yearQuery(from: 2020, to: 2022)
        precondition(q == [URLQueryItem(name: "year_min", value: "2020"), URLQueryItem(name: "year_max", value: "2022")])
        precondition(CatalogFilterPolicy.yearQuery(from: nil, to: 2000).map(\.name) == ["year_max"])
        precondition(CatalogFilterPolicy.releaseYear("12 января 2020") == 2020)
        precondition(CatalogFilterPolicy.releaseYear("2023-01-02") == 2023)
        precondition(CatalogFilterPolicy.releaseYear("") == nil)
        precondition(CatalogFilterPolicy.contains(2020, from: 2020, to: 2022))
        precondition(!CatalogFilterPolicy.contains(2023, from: 2020, to: 2022))
        precondition(CatalogFilterPolicy.includesSite([1, 4], siteID: 1))
        precondition(!CatalogFilterPolicy.includesSite([1, 4], siteID: 5))
        precondition(CatalogFilterPolicy.includesSite(nil, siteID: 5))
        precondition(!CatalogFilterPolicy.includesSite([], siteID: 5))
        print("Catalog filter policy tests passed")
    }
}

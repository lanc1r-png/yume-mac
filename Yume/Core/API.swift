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

// MARK: - API
enum APIError: LocalizedError {
    case badURL, http(Int, String), noVideo
    var errorDescription: String? {
        switch self {
        case .badURL: return "Некорректный адрес запроса"
        case .http(let c, let body):
            // ответ сайта — JSON с \u-кодами: достаём из него читаемые сообщения
            if let d = body.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: d) {
                var msgs: [String] = []
                func walk(_ v: Any) {
                    if let s = v as? String { msgs.append(s) }
                    else if let a = v as? [Any] { a.forEach(walk) }
                    else if let o = v as? [String: Any] { o.keys.sorted().forEach { walk(o[$0]!) } }
                }
                walk(obj)
                if !msgs.isEmpty { return "Ошибка \(c): " + msgs.joined(separator: "; ") }
            }
            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
            if (500..<600).contains(c) || trimmed.hasPrefix("<") {
                return "Сайт временно недоступен (ошибка \(c)). Это сбой на стороне сервера, попробуйте ещё раз через минуту."
            }
            return "Сервер вернул ошибку \(c): \(body.prefix(200))"
        case .noVideo: return "Для этой серии нет доступного видео"
        }
    }
}

struct CatalogFilter: Hashable {
    var query: String = ""
    var sortBy: SortOption = .views
    var genres: Set<Int> = []
    var tags: Set<Int> = []
    var types: Set<Int> = []
    var statuses: Set<Int> = []

    var yearFrom: Int? = nil
    var yearTo: Int? = nil
    var hasYear: Bool { yearFrom != nil || yearTo != nil }
    var yearLabel: String { CatalogFilterPolicy.yearLabel(from: yearFrom, to: yearTo) }
    var activeCount: Int { genres.count + tags.count + types.count + statuses.count + (hasYear ? 1 : 0) }

    enum SortOption: String, CaseIterable, Identifiable {
        case rating = "rate_avg"
        case views = "views"
        case newest = "created_at"
        case lastEpisode = "last_episode_at"
        case name = "name"
        var id: String { rawValue }

        /// Названия полей сортировки у разных сайтов отличаются, пробуем по очереди.
        func aliases(_ site: LibSite) -> [String] {
            guard site.isBook else { return [rawValue] }
            switch self {
            case .rating: return ["rate_avg", "rating_score"]
            case .views: return ["views"]
            case .newest: return ["created_at"]
            case .lastEpisode: return ["last_chapter_at", "last_episode_at"]
            case .name: return ["name", "rus_name"]
            }
        }

        func label(_ ranobe: Bool) -> String {
            if ranobe && self == .lastEpisode { return "Последние обновления" }
            if ranobe && self == .views { return "По чтению" }
            return title
        }
        var title: String {
            switch self {
            case .rating: return "По рейтингу"
            case .views: return "По просмотрам"
            case .newest: return "Новинки"
            case .lastEpisode: return "Свежие серии"
            case .name: return "По названию"
            }
        }
    }
}

/// Native network scheduler; the API host is shared across Lib platforms.
enum RequestGate {
    @TaskLocal static var background = false
    @TaskLocal static var refreshMetadata = false
    static let engine = SmartNetworkEngine { host, until in
        if host == "api.cdnlibs.org" {
            Task { @MainActor in RateLimitState.shared.pause(until: until) }
        }
    }

    static func inBackground<T>(_ work: () async throws -> T) async rethrows -> T {
        try await $background.withValue(true) { try await work() }
    }
}

/// Informational only: the scheduler resumes queued requests itself.
@MainActor
final class RateLimitState: ObservableObject {
    static let shared = RateLimitState()
    @Published private(set) var until: Date?

    private var resumeTask: Task<Void, Never>?

    func pause(until d: Date) {
        guard d > Date() else { return }
        if let current = until, current >= d { return }
        until = d
        resumeTask?.cancel()
        resumeTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let remaining = d.timeIntervalSinceNow
                if remaining <= 0 { break }
                do {
                    try await Task.sleep(nanoseconds: UInt64(min(remaining, 60) * 1_000_000_000))
                } catch { return }
            }
            guard !Task.isCancelled, let self, self.until == d else { return }
            self.until = nil
            self.resumeTask = nil
        }
    }
}

struct RateLimitBanner: View {
    @ObservedObject private var state = RateLimitState.shared
    var body: some View {
        if let u = state.until {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let left = max(0, Int(min(86400 * 365, u.timeIntervalSince(ctx.date).rounded(.up))))
                HStack(spacing: 8) {
                    Image(systemName: "hourglass").font(.footnote.weight(.semibold))
                    Text("Lib API · пауза \(left) с")
                        .font(.footnote.weight(.semibold).monospacedDigit())
                }
                .accessibilityLabel("Общий API временно ограничил запросы. Осталось \(left) секунд.")
                .foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Capsule().fill(Color.black.opacity(0.75)))
                .glassCapsule()
                .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
            }
            .transition(.move(edge: .top).combined(with: .opacity))
            .padding(.top, 6)
            .allowsHitTesting(false)
        }
    }
}

actor AnimelibAPI {
    static let shared = AnimelibAPI()

    /// One shared scheduler; safe reads can recover from one temporary server outage.
    /// Mutations are never automatically repeated by this transport.
    private func send(_ req: URLRequest, metadata: Bool = false) async throws -> (Data, URLResponse) {
        let read = SmartNetworkPolicy.safeRead(req)
        let result = try await RequestGate.engine.data(for: req, session: session,
            background: RequestGate.background, retries: 1, coalesce: read,
            cacheMetadata: metadata, refresh: RequestGate.refreshMetadata)
        if read, let http = result.1 as? HTTPURLResponse, [502, 503, 504].contains(http.statusCode) {
            try await Task.sleep(nanoseconds: 1_500_000_000)
            return try await RequestGate.engine.data(for: req, session: session,
                background: RequestGate.background, retries: 0, coalesce: true,
                cacheMetadata: metadata, refresh: true)
        }
        return result
    }

    private let apiURL = "https://api.cdnlibs.org/api"
    private let session: URLSession
    private let decoder = JSONDecoder()
    private var cachedServers: [String: [VideoServer]] = [:]

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.httpMaximumConnectionsPerHost = 2
        // The scheduler scopes metadata to request headers and session identity.
        cfg.urlCache = nil
        session = URLSession(configuration: cfg)
    }

    nonisolated var siteHeaders: [String: String] { headers(for: LibSite.current) }

    nonisolated func headers(for site: LibSite) -> [String: String] {
        ["Referer": site.referer, "Origin": site.origin, "Site-Id": site.id]
    }

    nonisolated var playbackHeaders: [String: String] {
        ["Referer": "https://v5.animelib.org/", "Origin": "https://v5.animelib.org"]
    }

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = [], as type: T.Type, site: LibSite? = nil) async throws -> T {
        guard var comps = URLComponents(string: apiURL + path) else { throw APIError.badURL }
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else { throw APIError.badURL }
        var req = URLRequest(url: url)
        for (k, v) in headers(for: site ?? LibSite.current) { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        // вошедшему пользователю сайт показывает и тайтлы 18+ (гостям они скрыты)
        let tok = Keychain.get("lib.token")
        if let t = tok { req.setValue("Bearer " + t, forHTTPHeaderField: "Authorization") }
        var (data, resp) = try await send(req, metadata: true)
        if tok != nil, let http = resp as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
            req.setValue(nil, forHTTPHeaderField: "Authorization")   // токен устарел: пробуем как гость
            warnGuestFallback()
            (data, resp) = try await send(req, metadata: true)
        }
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let body = String(data: data.prefix(1500), encoding: .utf8) ?? ""
            throw APIError.http(http.statusCode, body)
        }
        return try decoder.decode(T.self, from: data)
    }

    /// Same explicit site and people endpoints used by Yume iOS. Never fall back to another site.
    func universalTitles(site: LibSite, query: String, page: Int, authorID: Int?) async throws -> (items: [Anime], hasNext: Bool) {
        var q: [URLQueryItem] = [.init(name: "site_id[]", value: site.id),
            .init(name: "page", value: String(page)), .init(name: "limit", value: "30")]
        if let authorID {
            q += [.init(name: "target_id", value: String(authorID)), .init(name: "target_model", value: "people"),
                  .init(name: "fields[]", value: "authors")]
        } else { q.append(.init(name: "q", value: query)) }
        let r = try await get(site.apiPath, query: q, as: Envelope<[Anime]>.self, site: site)
        let items = r.data.filter { a in
            guard a.id > 0, CatalogFilterPolicy.includesSite(a.siteIDs, siteID: Int(site.id) ?? -1) else { return false }
            if let authorID, let authors = a.authors { return authors.contains { $0.id == authorID } }
            return true
        }
        return (items, r.meta?.hasNextPage ?? !r.data.isEmpty)
    }

    func universalPeople(query: String, page: Int) async throws -> (items: [UniversalPerson], hasNext: Bool) {
        let q: [URLQueryItem] = [.init(name: "q", value: query), .init(name: "page", value: String(page)),
            .init(name: "limit", value: "35")]
        let r = try await get("/people", query: q, as: Envelope<[UniversalPerson]>.self, site: .anime)
        return (r.data.filter { $0.id > 0 && !$0.name.isEmpty }, r.meta?.hasNextPage ?? !r.data.isEmpty)
    }

    func catalog(filter: CatalogFilter, page: Int, site: LibSite = LibSite.current) async throws -> (items: [Anime], hasNext: Bool) {
        guard CatalogFilterPolicy.valid(from: filter.yearFrom, to: filter.yearTo) else {
            throw CatalogFilterPolicy.UnsupportedYearFilter()
        }
        var lastError: Error = APIError.badURL
        let wantAge = UserDefaults.standard.object(forKey: "set.adult") as? Bool ?? true
        let ages = wantAge ? await ageIDs(site: site) : []
        for sort in filter.sortBy.aliases(site) {
            for withSite in [true, false] {
                for withAge in (ages.isEmpty ? [false] : [true, false]) {
                    do {
                        return try await fetchCatalog(filter: filter, page: page, withSite: withSite, sort: sort, site: site,
                                                      ages: withAge ? ages : [])
                    } catch APIError.http(let code, let body) where code == 422 || code == 400 {
                        lastError = APIError.http(code, body)
                    }
                }
            }
        }
        throw lastError
    }

    /// «По рейтингу» без тайтлов с парой оценок: иначе наверх попадает всё, что оценили один-два человека на десятку.
    func catalogRated(filter: CatalogFilter, startPage: Int, site: LibSite = LibSite.current) async throws -> (items: [Anime], hasNext: Bool, next: Int) {
        let minVotes = site.isBook ? 300 : 500
        var page = startPage
        var out: [Anime] = []
        var firstRaw: [Anime] = []
        var hasNext = true
        // At most six sequential pages; no speculative four-page bursts.
        for _ in 0..<6 {
            try Task.checkCancellation()
            guard hasNext, out.count < 18 else { break }
            let r = try await catalog(filter: filter, page: page, site: site)
            if firstRaw.isEmpty { firstRaw = r.items }
            out += r.items.filter { ($0.rateVotes ?? Int.max) >= minVotes }
            hasNext = r.hasNext
            page += 1
        }
        return (out.isEmpty ? firstRaw : out, hasNext, page)
    }

    private func fetchCatalog(filter: CatalogFilter, page: Int, withSite: Bool, sort: String, site: LibSite, ages: [Int] = []) async throws -> (items: [Anime], hasNext: Bool) {
        var q: [URLQueryItem] = [
            .init(name: "page", value: String(page)),
            .init(name: "sort_by", value: sort),
            .init(name: "sort_type", value: "desc"),
        ]
        if withSite { q.append(.init(name: "site_id[]", value: site.id)) }
        let text = filter.query.trimmingCharacters(in: .whitespaces)
        if !text.isEmpty { q.append(.init(name: "q", value: text)) }
        for id in filter.genres.sorted() { q.append(.init(name: "genres[]", value: String(id))) }
        for id in filter.tags.sorted() { q.append(.init(name: "tags[]", value: String(id))) }
        for id in filter.types.sorted() { q.append(.init(name: "types[]", value: String(id))) }
        for id in filter.statuses.sorted() { q.append(.init(name: "status[]", value: String(id))) }
        // Без этого параметра сайт скрывает часть тайтлов с возрастным ограничением (18+) даже у вошедшего пользователя
        for id in ages { q.append(.init(name: "caution[]", value: String(id))) }
        q += CatalogFilterPolicy.yearQuery(from: filter.yearFrom, to: filter.yearTo)
        let r = try await get(site.apiPath, query: q, as: Envelope<[Anime]>.self, site: site)
        let scoped = r.data.filter { CatalogFilterPolicy.includesSite($0.siteIDs, siteID: Int(site.id) ?? -1) }
        if filter.hasYear, scoped.contains(where: {
            guard let year = CatalogFilterPolicy.releaseYear($0.releaseDateString) else { return false }
            return !CatalogFilterPolicy.contains(year, from: filter.yearFrom, to: filter.yearTo)
        }) { throw CatalogFilterPolicy.UnsupportedYearFilter() }
        // Unknown-year records are omitted; do not pretend a missing date matches the range.
        let items = filter.hasYear ? scoped.filter {
            guard let year = CatalogFilterPolicy.releaseYear($0.releaseDateString) else { return false }
            return CatalogFilterPolicy.contains(year, from: filter.yearFrom, to: filter.yearTo)
        } : scoped
        let hasNext = r.meta?.hasNextPage ?? !r.data.isEmpty
        return (items, hasNext)
    }

    private var agesBySite: [String: [Int]] = [:]

    /// Все возрастные ограничения сайта (справочник), чтобы запрашивать каталог без скрытия 18+.
    func ageIDs(site: LibSite) async -> [Int] {
        if let c = agesBySite[site.id] { return c }
        let q = [URLQueryItem(name: "fields[]", value: "ageRestriction")]
        guard let dict = try? await get("/constants", query: q, as: Envelope<[String: [NamedItem]]>.self, site: site).data else { return [] }
        let list = dict["ageRestriction"] ?? dict["age_restriction"] ?? dict.values.first ?? []
        let ids = list.compactMap { $0.id }
        if !ids.isEmpty { agesBySite[site.id] = ids }
        return ids
    }

    private var lastGuestWarn = Date.distantPast

    private func warnGuestFallback() {
        guard Date().timeIntervalSince(lastGuestWarn) > 120 else { return }
        lastGuestWarn = Date()
        Task { @MainActor in
            AppRouter.shared.toast = "Сайт не принял вход: зайдите заново в профиле, иначе 18+ не видны"
        }
    }

    private var authorParam: [String: String] = [:]

    /// Все тайтлы одного автора. Имя параметра фильтра сайт нигде не описывает,
    /// поэтому пробуем варианты (по id и по slug) и принимаем тот, что реально меняет выдачу.
    func byAuthor(_ id: Int, slug: String?, page: Int) async throws -> (items: [Anime], hasNext: Bool) {
        let site = LibSite.current
        func run(_ extra: [URLQueryItem]) async throws -> (items: [Anime], hasNext: Bool) {
            for withSite in [true, false] {
                var q: [URLQueryItem] = [
                    .init(name: "page", value: String(page)),
                    .init(name: "sort_by", value: "rate_avg"),
                    .init(name: "sort_type", value: "desc")
                ] + extra
                if withSite { q.append(.init(name: "site_id[]", value: site.id)) }
                do {
                    let r = try await get(site.apiPath, query: q, as: Envelope<[Anime]>.self, site: site)
                    return (r.data, r.meta?.hasNextPage ?? !r.data.isEmpty)
                } catch APIError.http(let code, _) where (code == 422 || code == 400) && withSite {
                    continue
                }
            }
            throw APIError.badURL
        }
        // Настоящий запрос сайта: тайтлы автора = каталог с target_id и target_model=people.
        do {
            return try await run([.init(name: "target_id", value: String(id)),
                                  .init(name: "target_model", value: "people")])
        } catch APIError.http(let code, _) where [400, 404, 422].contains(code) {
        } catch APIError.badURL { }
        // Уже найденный параметр: имя и вид значения («id» или «slug»).
        if let known = authorParam[site.key] {
            let parts = known.split(separator: "|").map(String.init)
            let value = (parts.count > 1 && parts[1] == "slug") ? (slug ?? String(id)) : String(id)
            return try await run([.init(name: parts[0], value: value)])
        }
        let baseline = try await run([]).items.map { $0.id }
        let names = ["authors[]", "people[]", "author[]", "peoples[]", "persons[]", "authors", "people",
                     "author", "person", "artists[]", "creators[]", "staff[]", "people_id", "author_id"]
        var values: [(String, String)] = [("id", String(id))]
        if let sl = slug, !sl.isEmpty { values.append(("slug", sl)) }
        var log: [String] = []
        for (kind, value) in values {
            for name in names.prefix(4) {
                try Task.checkCancellation()
                do {
                    let r = try await run([.init(name: name, value: value)])
                    let ids = r.items.map { $0.id }
                    if !ids.isEmpty && ids != baseline {
                        authorParam[site.key] = "\(name)|\(kind)"
                        return r
                    }
                    log.append("\(name)=\(kind): \(ids.isEmpty ? "пусто" : "как в общем списке")")
                } catch APIError.http(let code, _) where [400, 404, 422].contains(code) {
                    log.append("\(name)=\(kind): \(code)")
                } catch APIError.badURL {
                    log.append("\(name)=\(kind): сбой")
                }
            }
        }
        // Запасной путь: страница автора сама может отдавать список его работ.
        let key = (slug?.isEmpty == false) ? slug! : String(id)
        var tryLog: [String] = []
        if page == 1 {
            let tail = site.apiPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            var tries: [(String, [URLQueryItem])] = [("/people/\(key)", [])]
            for f in ["titles", "manga", "anime", "ranobe", "works", "books", "comics", "projects"] {
                tries.append(("/people/\(key)", [.init(name: "fields[]", value: f)]))
            }
            for sub in ["titles", "works", tail, "books", "projects"] {
                tries.append(("/people/\(key)/\(sub)", []))
            }
            for (path, q) in tries.prefix(6) {
                try Task.checkCancellation()
                let label = path + (q.isEmpty ? "" : "?" + q.map { $0.name + "=" + ($0.value ?? "") }.joined(separator: "&"))
                do {
                    let data = try await rawData(path, query: q, site: site)
                    guard let root = J.obj(data) else { tryLog.append("\(label): не JSON"); continue }
                    let found = titlesIn(root, site: site)
                    if !found.isEmpty { return (found, false) }
                    tryLog.append("\(label): ответ есть, тайтлов нет")
                } catch APIError.http(let code, _) where [400, 404, 422].contains(code) {
                    tryLog.append("\(label): HTTP \(code)")
                } catch APIError.badURL {
                    tryLog.append("\(label): сбой")
                }
            }
        }
        throw APIError.http(404, "Фильтр по автору не сработал (параметры каталога не меняют выдачу).\n"
                            + tryLog.joined(separator: "\n"))
    }

    /// Собирает тайтлы из любого ответа: объекты с id и slug_url (авторов, людей и команды пропускаем).
    private func titlesIn(_ root: Any, onlyAnime: Bool = false, site: LibSite = LibSite.current) -> [Anime] {
        var out: [Anime] = []
        var seen = Set<Int>()
        let siteKey = site.key
        func walk(_ v: Any) {
            if let d = v as? [String: Any] {
                let model = (d["model"] as? String)?.lowercased() ?? ""
                let isTitleLike = J.int(d["id"]) != nil && d["slug_url"] != nil
                    && !["people", "user", "team"].contains(model)
                let sameSite = !["anime", "manga", "ranobe", "hentai"].contains(model) || model == siteKey
                let wanted = onlyAnime ? (model == "anime" && isTitleLike) : sameSite
                if isTitleLike, wanted,
                   let data = try? JSONSerialization.data(withJSONObject: d),
                   let a = try? decoder.decode(Anime.self, from: data) {
                    if seen.insert(a.id).inserted { out.append(a) }
                    return
                }
                for x in d.values { walk(x) }
            } else if let arr = v as? [Any] {
                for x in arr { walk(x) }
            }
        }
        walk(root)
        return out
    }

    /// «Похожие» и «Связанное» для карточки тайтла (формат ответа разбираем мягко).
    func similarTitles(slug: String) async -> (similar: [Anime], related: [Anime], adapt: [Anime], note: String) {
        let site = LibSite.current
        let base = site.apiPath + "/" + slug
        var notes: [String] = []
        var lists: [[Anime]] = []
        var adapt: [Anime] = []
        for sub in ["similar", "relations"] {
            do {
                let data = try await rawData(base + "/" + sub, site: site)
                if let root = J.obj(data) {
                    lists.append(titlesIn(root, site: site).filter { $0.slugUrl != slug })
                    if sub == "relations", site.isBook { adapt = titlesIn(root, onlyAnime: true, site: site) }
                } else {
                    lists.append([])
                    notes.append("\(sub): не JSON")
                }
            } catch {
                lists.append([])
                notes.append("\(sub): \(error.localizedDescription)")
            }
        }
        let sim = lists[0]
        let simIDs = Set(sim.map { $0.id })
        let rel = lists[1].filter { !simIDs.contains($0.id) }
        return (sim, rel, adapt, notes.joined(separator: "; "))
    }

    /// Списки жанров, тегов, типов и статусов берём у сайта.
    func filterOptions(site: LibSite = LibSite.current) async -> FilterOptions {
        var o = FilterOptions()
        o.genres = await constantList("genres", keys: ["genres"], site: site)
        o.tags = await constantList("tags", keys: ["tags"], site: site)
        o.types = await constantList("types", keys: ["types", "type"], site: site)
        o.statuses = await constantList("status", keys: ["status", "statuses"], site: site)
        return o
    }

    private func constantList(_ field: String, keys: [String], site: LibSite) async -> [NamedItem] {
        let q = [URLQueryItem(name: "fields[]", value: field)]
        guard let dict = try? await get("/constants", query: q, as: Envelope<[String: [NamedItem]]>.self, site: site).data else {
            return []
        }
        var list: [NamedItem] = []
        for k in keys {
            if let v = dict[k] { list = v; break }
        }
        if list.isEmpty { list = dict.values.first ?? [] }
        return list.filter { $0.id != nil && !$0.title.isEmpty }
    }

    /// `site` — для фоновых задач (загрузки): запрос идёт к сайту задачи, даже если ты переключил вкладку.
    func rawData(_ path: String, query: [URLQueryItem] = [], token: String? = nil,
                 method: String = "GET", json: [String: Any]? = nil, site: LibSite? = nil) async throws -> Data {
        guard var comps = URLComponents(string: apiURL + path) else { throw APIError.badURL }
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else { throw APIError.badURL }
        var req = URLRequest(url: url)
        for (k, v) in headers(for: site ?? LibSite.current) { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        // у HentaiLib контент закрыт для гостей: отправляем токен вошедшего пользователя
        let auth = token ?? Keychain.get("lib.token")
        if let t = auth { req.setValue("Bearer " + t, forHTTPHeaderField: "Authorization") }
        req.httpMethod = method
        if let j = json {
            req.httpBody = try JSONSerialization.data(withJSONObject: j)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var (data, resp) = try await send(req, metadata: SmartNetworkPolicy.metadataTTL(req) != nil)
        if SmartNetworkPolicy.safeRead(req), token == nil, auth != nil,
           let http = resp as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
            req.setValue(nil, forHTTPHeaderField: "Authorization")
            (data, resp) = try await send(req, metadata: SmartNetworkPolicy.metadataTTL(req) != nil)
        }
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw APIError.http(http.statusCode, String(data: data.prefix(1500), encoding: .utf8) ?? "")
        }
        return data
    }

    func rawText(_ path: String, query: [URLQueryItem] = [], token: String? = nil, site: LibSite? = nil) async -> String {
        guard var comps = URLComponents(string: apiURL + path) else { return "bad url" }
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else { return "bad url" }
        var req = URLRequest(url: url)
        for (k, v) in headers(for: site ?? LibSite.current) { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let t = token { req.setValue("Bearer " + t, forHTTPHeaderField: "Authorization") }
        do {
            let (data, resp) = try await send(req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return "HTTP \(code)\n" + (String(data: data.prefix(1800), encoding: .utf8) ?? "")
        } catch {
            return "Ошибка: \(error.localizedDescription)"
        }
    }

    func details(slug: String) async throws -> Anime {
        let base = ["summary", "genres", "authors", "otherNames"]
        func query(_ f: [String]) -> [URLQueryItem] { f.map { URLQueryItem(name: "fields[]", value: $0) } }
        let site = LibSite.current
        let path = site.apiPath + "/" + slug
        do {
            return try await get(path, query: query(base + ["tags", "rate_avg"]), as: Envelope<Anime>.self, site: site).data
        } catch APIError.http(let code, _) where code == 400 || code == 422 {
            do {
                return try await get(path, query: query(base + ["rate_avg"]), as: Envelope<Anime>.self, site: site).data
            } catch APIError.http(let code, _) where code == 400 || code == 422 {
                return try await get(path, query: query(base), as: Envelope<Anime>.self, site: site).data
            }
        } catch is DecodingError {
            return try await get(path, query: query(base), as: Envelope<Anime>.self, site: site).data
        }
    }

    /// Сколько серий/глав у тайтла и когда вышла последняя (если сайт сообщает дату).
    func updateInfo(slug: String?, site: LibSite = LibSite.current) async -> (count: Int?, date: String?) {
        guard let slug, !slug.isEmpty else { return (nil, nil) }
        let path = site.apiPath + "/" + slug
        guard let data = try? await rawData(path, site: site), let root = J.obj(data) else { return (nil, nil) }
        return FavUpdate.parse(root)
    }

    func episodes(animeID: Int) async throws -> [EpisodeShort] {
        let q = [URLQueryItem(name: "anime_id", value: String(animeID))]
        return try await get("/episodes", query: q, as: Envelope<[EpisodeShort]>.self).data
    }

    func episodeDetail(id: Int) async throws -> EpisodeDetail {
        try await get("/episodes/\(id)", as: Envelope<EpisodeDetail>.self).data
    }

    private(set) var variantNote = ""

    private func videoServers(site: LibSite) async throws -> [VideoServer] {
        if let c = cachedServers[site.key], !c.isEmpty { return c }
        let q = [URLQueryItem(name: "fields[]", value: "videoServers")]
        let data = try await rawData("/constants", query: q, site: site)
        guard let root = J.obj(data) as? [String: Any] else { return [] }
        let d = (root["data"] as? [String: Any]) ?? root
        let arr = (d["videoServers"] as? [[String: Any]]) ?? []
        let list = arr.compactMap { e -> VideoServer? in
            guard let u = J.str(e["url"]) else { return nil }
            return VideoServer(id: J.str(e["id"]), label: J.str(e["label"]), url: u)
        }
        if !list.isEmpty { cachedServers[site.key] = list }
        return list
    }

    func variants(episodeID: Int, site: LibSite = LibSite.current) async throws -> [PlayableVariant] {
        let result = try await variantsWithNote(episodeID: episodeID, site: site)
        return result.variants
    }

    func variantsWithNote(episodeID: Int, site: LibSite) async throws -> (variants: [PlayableVariant], note: String) {
        let token = Keychain.get("lib.token")
        async let dataTask = rawData("/episodes/\(episodeID)", token: token, site: site)
        async let serversTask = videoServers(site: site)
        let data = try await dataTask
        let servers = (try? await serversTask) ?? []
        let mainServer = servers.first { ($0.id ?? "").lowercased().contains("main") } ?? servers.first
        let base: String? = mainServer?.url
        let otherBases: [String] = servers.compactMap { $0.url }.filter { $0 != base }

        guard let root = J.obj(data) as? [String: Any] else { throw APIError.badURL }
        let d = (root["data"] as? [String: Any]) ?? root
        let players = (d["players"] as? [[String: Any]]) ?? []

        var native: [PlayableVariant] = []
        var web: [PlayableVariant] = []
        var seen: [String: Int] = [:]
        for p in players {
            let name = J.str(p["player"]) ?? ""
            seen[name, default: 0] += 1
            let team = J.str((p["team"] as? [String: Any])?["name"]) ?? "—"
            let tt = p["translation_type"] as? [String: Any]
            let kind = J.str(tt?["label"]) ?? J.str(tt?["title"]) ?? J.str(tt?["name"]) ?? ""
            let label = kind.isEmpty ? team : "\(team) (\(kind))"

            if name.lowercased() == "animelib" {
                guard let base = base else { continue }
                let video = p["video"] as? [String: Any]
                let list = (video?["quality"] as? [[String: Any]]) ?? []
                let sub: URL? = ((p["subtitles"] as? [[String: Any]])?.first).flatMap { J.str($0["src"]) }
                    .flatMap { URL(string: absolute($0, base: base)) }
                var options: [PlayableVariant] = []
                for q in list.sorted(by: { (J.int($0["quality"]) ?? 0) > (J.int($1["quality"]) ?? 0) }) {
                    guard let href = J.str(q["href"]), let url = URL(string: absolute(href, base: base)) else { continue }
                    let h = J.int(q["quality"]).map { "\($0)p" } ?? "—"
                    var opt = PlayableVariant(title: h, url: url, subtitle: sub)
                    opt.alts = otherBases.compactMap { URL(string: absolute(href, base: $0)) }
                    options.append(opt)
                }
                guard let best = options.first else { continue }
                var v = PlayableVariant(title: label, url: best.url, subtitle: sub)
                v.player = "Animelib"
                v.options = options
                native.append(v)
            } else if let src = J.str(p["src"]) {
                let full = src.hasPrefix("//") ? "https:" + src : src
                if let url = URL(string: full) {
                    let isK = full.contains("kodik")
                    var v = PlayableVariant(title: "\(label) · \(name.isEmpty ? "Плеер" : name)", url: url,
                                            subtitle: nil, isWeb: true, kodik: isK)
                    v.player = name.isEmpty ? "Плеер" : name
                    web.append(v)
                }
            }
        }

        var note = ""
        if native.isEmpty {
            let list = seen.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" }.joined(separator: ", ")
            if seen.keys.contains(where: { $0.lowercased() == "animelib" }) {
                note = base == nil
                    ? "Animelib: адрес видео-сервера не получен (в ответе: \(list))"
                    : "Animelib: в ответе есть плеер, но без ссылок на видео"
            } else {
                note = token == nil
                    ? "Свой плеер Animelib для этой серии не отдан. Возможно, нужно войти в аккаунт (Профиль). Сейчас играет Kodik."
                    : "Свой плеер Animelib для этой серии не отдан сервером, играет Kodik (в ответе: \(list.isEmpty ? "пусто" : list))"
            }
        }
        variantNote = note

        let result = native + web
        if result.isEmpty { throw APIError.noVideo }
        return (result, note)
    }

    private func absolute(_ href: String, base: String) -> String {
        if href.hasPrefix("http") { return href }
        if href.hasPrefix("//") { return "https:" + href }
        let b = base.hasSuffix("/") ? String(base.dropLast()) : base
        let h = href.hasPrefix("/") ? href : "/" + href
        return b + "/" + h
    }
}

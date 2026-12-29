import SwiftUI

enum UniversalSearchMode: String, CaseIterable {
    case titles = "Тайтлы", authors = "Авторы", library = "Моя библиотека", notes = "Заметки"
    var remote: Bool { self == .titles || self == .authors }
}

enum UniversalScope: String, CaseIterable, Identifiable {
    case all = "Все основные", anime = "Аниме", manga = "Манга", ranobe = "Ранобэ", hentai = "Хентай"
    var id: String { rawValue }
    var sites: [LibSite] {
        switch self {
        case .all: return [.anime, .manga, .ranobe]
        case .anime: return [.anime]
        case .manga: return [.manga]
        case .ranobe: return [.ranobe]
        case .hentai: return [.hentai]
        }
    }
}

struct UniversalPerson: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String
    let aliases: [String]
    let slug: String?
    init(id: Int, name: String, aliases: [String] = [], slug: String?) {
        self.id = id; self.name = name; self.aliases = aliases; self.slug = slug
    }
    private enum CodingKeys: String, CodingKey { case id, name, rusName = "rus_name", engName = "eng_name", slug = "slug_url" }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let n = try? c.decode(Int.self, forKey: .id) { id = n }
        else { id = Int(try c.decode(String.self, forKey: .id)) ?? 0 }
        let names = [try? c.decode(String.self, forKey: .rusName), try? c.decode(String.self, forKey: .name),
                     try? c.decode(String.self, forKey: .engName)].compactMap { $0 }.filter { !$0.isEmpty }
        name = names.first ?? ""
        aliases = names
        slug = try? c.decode(String.self, forKey: .slug)
    }
}

struct UniversalTitle: Identifiable {
    let site: LibSite
    let anime: Anime
    var local = false
    var downloaded = false
    var tags: [String] = []
    var match = 0
    var id: String { UniversalSearchPolicy.key(site: site.key, id: anime.id) }
    var names: [String] { [anime.displayTitle, anime.name, anime.rusName, anime.engName].compactMap { $0 } + (anime.otherNames ?? []) }
    var metadata: [String] { (anime.authors ?? []).map(\.title) + (anime.genres ?? []).map(\.title) + (anime.tags ?? []).map(\.title) + tags }
}

struct UniversalNote: Identifiable {
    let id: UUID
    let site: LibSite
    let titleID: Int
    let title: UniversalTitle?
    let chapter: String
    let snippet: String
    let note: String
    var displayTitle: String { title?.anime.displayTitle ?? "Тайтл №\(titleID)" }
}

private struct UniversalPage {
    var titles: [UniversalTitle] = []
    var query = ""
    var page = 1
    var more = false
    var loading = false
    var error: String?
}

@MainActor
final class UniversalSearchModel: ObservableObject {
    @Published private var pages: [String: UniversalPage] = [:]
    @Published private(set) var localTitles: [UniversalTitle] = []
    @Published private(set) var people: [UniversalPerson] = []
    @Published private(set) var notes: [UniversalNote] = []
    @Published private(set) var peopleError: String?
    @Published private(set) var peopleLoading = false
    @Published private(set) var peopleMore = false
    @Published private(set) var refining = false
    @Published private(set) var searching = false
    private var peoplePage = 1
    private var peopleQuery = ""
    private var generation = UUID()
    private var index: [String: UniversalTitle] = [:]
    // Remote responses stay in the account-scoped SmartNetworkEngine cache; no global title index on disk.

    private func localIndex(sites: [LibSite]) -> [UniversalTitle] {
        var out: [String: UniversalTitle] = [:]
        for site in sites {
            let history: HistoryStore = site.isHentai ? .hentai : site.isManga ? .manga : site.isRanobe ? .novels : .shared
            let favorites = FavoritesStore.store(for: site).items
            let pinned = QuickAccessStore.shared.items.filter { $0.site == site.key }.map(\.anime)
            let known = history.items.map(\.anime) + favorites + pinned
            let store = site.isManga ? OfflineStore.manga : OfflineStore.shared
            let offline = site.isBook ? store.entries : [:]
            let knownSlugs = Dictionary(grouping: known, by: \.id).mapValues { Set($0.compactMap(\.slugUrl)) }
            let otherSite = site.isHentai ? LibSite.manga : LibSite.hentai
            let otherHistory: HistoryStore = site.isHentai ? .manga : .hentai
            let otherKnown = site.isManga
                ? otherHistory.items.map(\.anime) + FavoritesStore.store(for: otherSite).items
                    + QuickAccessStore.shared.items.filter { $0.site == otherSite.key }.map(\.anime)
                : []
            let otherSlugs = Dictionary(grouping: otherKnown, by: \.id).mapValues { Set($0.compactMap(\.slugUrl)) }
            func insert(_ a: Anime, downloaded: Bool) {
                guard a.id > 0 else { return }
                let key = UniversalSearchPolicy.key(site: site.key, id: a.id)
                if var old = out[key] {
                    old.downloaded = old.downloaded || downloaded
                    if (a.authors?.count ?? 0) > (old.anime.authors?.count ?? 0), a.slugUrl == old.anime.slugUrl {
                        old = UniversalTitle(site: site, anime: a, local: true, downloaded: old.downloaded, tags: old.tags)
                    }
                    out[key] = old
                } else {
                    out[key] = UniversalTitle(site: site, anime: a, local: true, downloaded: downloaded, tags: LibraryCollectionsStore.shared.personal(a.id, site: site).tags)
                }
            }
            for a in known { insert(a, downloaded: false) }
            for entry in offline.values where store.accepts(entry.novel, site: site) {
                // Older Manga/Hentai share a manifest. Use an explicit site id or an exact known slug;
                // do not infer ownership of an unknown record from its numeric id.
                let explicit = entry.novel.siteIDs.map { ids in ids.contains(Int(site.id) ?? -1)
                    && !(site.isManga && ids.contains(Int(site.isHentai ? LibSite.manga.id : LibSite.hentai.id) ?? -1)) } ?? false
                let knownMatch = entry.novel.slugUrl.map {
                    knownSlugs[entry.novel.id]?.contains($0) == true && otherSlugs[entry.novel.id]?.contains($0) != true
                } ?? false
                if entry.sourceSite == site.key || site.isRanobe || explicit || (entry.novel.siteIDs == nil && knownMatch) {
                    insert(entry.novel, downloaded: !entry.files.isEmpty)
                }
            }
        }
        return Array(out.values)
    }

    static nonisolated func rank(_ values: [UniversalTitle], query: String, onlyLocal: Bool, author: UniversalPerson?) -> [UniversalTitle] {
        values.compactMap { value -> UniversalTitle? in
            guard !onlyLocal || value.local else { return nil }
            var v = value
            if let author {
                v.match = (value.anime.authors ?? []).contains(where: { $0.id == author.id }) ? 100 : 0
            } else {
                let titleScore = UniversalSearchPolicy.best(query: query, texts: value.names)
                let metaScore = UniversalSearchPolicy.best(query: query, texts: value.metadata)
                v.match = max(titleScore, max(0, metaScore - 14))
            }
            return v.match > 0 ? v : nil
        }.sorted { $0.match == $1.match ? $0.id < $1.id : $0.match > $1.match }
    }

    func results(site: LibSite) -> [UniversalTitle] {
        var byID: [String: UniversalTitle] = [:]
        for title in localTitles where title.site == site { byID[title.id] = title }
        for var title in pages[site.key]?.titles ?? [] {
            if let old = byID[title.id] {
                title.local = old.local; title.downloaded = old.downloaded; title.tags = old.tags
                title.match = max(title.match, old.match)
            } else if let old = index[title.id] {
                title.local = old.local; title.downloaded = old.downloaded
            }
            byID[title.id] = title
        }
        return byID.values.sorted { $0.match == $1.match ? $0.id < $1.id : $0.match > $1.match }
    }
    func isLoading(_ site: LibSite) -> Bool { pages[site.key]?.loading == true }
    func error(_ site: LibSite) -> String? { pages[site.key]?.error }
    func hasMore(_ site: LibSite) -> Bool { pages[site.key]?.more == true }
    func queryUsed(_ site: LibSite) -> String? { pages[site.key]?.query }

    func invalidate() {
        generation = UUID()
        pages = [:]; localTitles = []; notes = []; people = []
        peopleError = nil; peopleMore = false; peopleLoading = false
        refining = true
        searching = false
    }

    func search(_ raw: String, scope: UniversalScope, mode: UniversalSearchMode, author: UniversalPerson?) async {
        let ticket = UUID()
        generation = ticket
        pages = [:]; localTitles = []; notes = []; people = []; peopleError = nil; peopleMore = false; peopleLoading = false
        refining = false
        searching = true
        defer { if generation == ticket { searching = false } }
        let query = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        guard !query.isEmpty || author != nil else { return }
        let local = localIndex(sites: scope.sites)
        index = Dictionary(uniqueKeysWithValues: local.map { ($0.id, $0) })
        if mode == .notes {
            let sites = Set(scope.sites.map(\.key))
            let marks = BookmarkStore.shared.items.map { ($0.id, $0.titleKey, $0.chapterLabel, $0.snippet, $0.note) }
                + HighlightStore.shared.items.map { ($0.id, $0.titleKey, $0.chapterLabel, $0.snippet, $0.note) }
            let candidates = marks.compactMap { mark -> UniversalNote? in
                guard let identity = UniversalSearchPolicy.noteIdentity(mark.1), sites.contains(identity.site),
                      let site = scope.sites.first(where: { $0.key == identity.site }) else { return nil }
                return UniversalNote(id: mark.0, site: site, titleID: identity.id,
                    title: index[UniversalSearchPolicy.key(site: identity.site, id: identity.id)], chapter: mark.2, snippet: mark.3, note: mark.4)
            }
            let result = await Task.detached(priority: .userInitiated) {
                candidates.map { ($0, UniversalSearchPolicy.best(query: query, texts: [$0.displayTitle, $0.chapter, $0.snippet, $0.note])) }
                    .filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.map { $0.0 }
            }.value
            guard generation == ticket, !Task.isCancelled else { return }
            notes = result; return
        }
        if mode == .authors && author == nil {
            var known = [Int: UniversalPerson]()
            for value in local {
                for a in value.anime.authors ?? [] {
                    if let id = a.id, id > 0, !a.title.isEmpty,
                       UniversalSearchPolicy.best(query: query, texts: [a.title]) > 0 {
                        known[id] = UniversalPerson(id: id, name: a.title, slug: a.slug)
                    }
                }
            }
            people = known.values.sorted { $0.name < $1.name }
            guard query.count >= 2 else { return }
            peoplePage = 1; peopleQuery = query
            await loadPeople(query: query, page: 1, ticket: ticket)
            return
        }
        let onlyLocal = mode == .library
        let ranked = await Task.detached(priority: .userInitiated) { Self.rank(local, query: query, onlyLocal: onlyLocal, author: author) }.value
        guard generation == ticket, !Task.isCancelled else { return }
        localTitles = ranked
        guard !onlyLocal, query.count >= 2 || author != nil else { return }
        // Each source publishes its own results as soon as it finishes.
        for site in scope.sites { pages[site.key] = UniversalPage(query: query, loading: true) }
        let suggestion = ranked.first(where: { $0.match >= 40 && $0.match < 80 })?.names.first
        await withTaskGroup(of: (LibSite, UniversalPage).self) { group in
            for site in scope.sites {
                group.addTask { (site, await Self.fetch(site: site, query: query, page: 1, author: author, suggestion: suggestion, allowRetry: true)) }
            }
            for await (site, result) in group {
                guard generation == ticket, !Task.isCancelled else { group.cancelAll(); return }
                pages[site.key] = result
            }
        }
    }

    private static nonisolated func fetch(site: LibSite, query: String, page: Int, author: UniversalPerson?, suggestion: String?, allowRetry: Bool) async -> UniversalPage {
        do {
            var used = query
            var response = try await AnimelibAPI.shared.universalTitles(site: site, query: query, page: page, authorID: author?.id)
            if allowRetry, author == nil, response.items.isEmpty {
                var variants: [String] = []
                if let candidate = UniversalSearchPolicy.fallback(query, localSuggestion: suggestion) { variants.append(candidate) }
                let normalized = UniversalSearchPolicy.normalize(query)
                if normalized.count >= 5 { variants.append(String(normalized.dropLast(2))) }
                var seen = Set([normalized])
                for candidate in variants.prefix(1) where seen.insert(UniversalSearchPolicy.normalize(candidate)).inserted {
                    try Task.checkCancellation()
                    let retry = try await AnimelibAPI.shared.universalTitles(site: site, query: candidate, page: 1, authorID: nil)
                    if !retry.items.isEmpty { response = retry; used = candidate; break }
                }
            }
            var seen = Set<Int>()
            let hits = response.items.filter { seen.insert($0.id).inserted }.map { a -> UniversalTitle in
                var value = UniversalTitle(site: site, anime: a)
                value.match = author != nil ? 100 : UniversalSearchPolicy.best(query: query, texts: value.names + value.metadata)
                return value
            }
            return UniversalPage(titles: hits, query: used, page: page, more: response.hasNext && !hits.isEmpty)
        } catch {
            return UniversalPage(query: query, page: page, error: "Не удалось получить результаты.")
        }
    }

    func loadMore(_ site: LibSite, author: UniversalPerson?) async {
        guard var current = pages[site.key], !current.loading, current.more || current.error != nil else { return }
        let ticket = generation
        current.loading = true; pages[site.key] = current
        let next = current.error != nil ? current.page : current.page + 1
        let result = await Self.fetch(site: site, query: current.query, page: next, author: author, suggestion: nil, allowRetry: next == 1)
        guard generation == ticket, !Task.isCancelled else { return }
        var seen = Set(current.titles.map(\.id))
        let new = result.titles.filter { seen.insert($0.id).inserted }
        pages[site.key] = UniversalPage(titles: current.titles + new, query: result.query, page: next,
            more: result.more && !new.isEmpty, error: result.error)
    }

    private func loadPeople(query: String, page: Int, ticket: UUID) async {
        peopleLoading = true; peopleError = nil
        do {
            var used = query
            var response = try await AnimelibAPI.shared.universalPeople(query: query, page: page)
            if page == 1, response.items.isEmpty, let variant = UniversalSearchPolicy.fallback(query) {
                let alternative = try await AnimelibAPI.shared.universalPeople(query: variant, page: 1)
                if !alternative.items.isEmpty { response = alternative; used = variant }
            }
            guard generation == ticket, !Task.isCancelled else { return }
            let merged = (people + response.items).reduce(into: [Int: UniversalPerson]()) { $0[$1.id] = $1 }
            people = merged.values.sorted {
                let a = UniversalSearchPolicy.best(query: query, texts: [$0.name] + $0.aliases)
                let b = UniversalSearchPolicy.best(query: query, texts: [$1.name] + $1.aliases)
                return a == b ? $0.name < $1.name : a > b
            }
            peopleQuery = used; peoplePage = page; peopleMore = response.hasNext
        } catch {
            guard generation == ticket, !Task.isCancelled else { return }
            peoplePage = page
            peopleError = "Поиск людей на сайте недоступен. Локальные совпадения сохранены."
        }
        if generation == ticket { peopleLoading = false }
    }

    func morePeople() async {
        guard !peopleLoading, peopleMore || peopleError != nil else { return }
        await loadPeople(query: peopleQuery, page: peopleError != nil ? peoplePage : peoplePage + 1, ticket: generation)
    }
}


struct UniversalSearchView: View {
    @Binding var query: String
    let select: (UniversalTitle) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var vm = UniversalSearchModel()
    @ObservedObject private var history = SearchHistory.shared
    @State private var scope: UniversalScope = .all
    @State private var mode: UniversalSearchMode = .titles
    @State private var author: UniversalPerson?
    @FocusState private var focused: Bool

    private var request: String { "\(scope.id)|\(mode.rawValue)|\(author?.id ?? 0)|\(query)" }
    private var emptyQuery: Bool { query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && author == nil }
    private var columns: [GridItem] { [GridItem(.adaptive(minimum: 265), spacing: 12, alignment: .top)] }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Поиск в Yume").font(.title2.bold())
                    Spacer()
                    Button("Готово") { dismiss() }
                        .macDialogCancel { dismiss() }
                }
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Название, имя автора или текст заметки", text: $query)
                        .textFieldStyle(.plain)
                        .focused($focused)
                        .onSubmit {
                            if mode.remote, scope != .hentai { history.add(query) }
                        }
                    if !query.isEmpty {
                        Button { query = ""; author = nil; focused = true } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Очистить поиск")
                    }
                }
                .padding(12)
                .glassShape(RoundedRectangle(cornerRadius: 12))
                Picker("Искать", selection: $mode) {
                    ForEach(UniversalSearchMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Платформа", selection: $scope) {
                    ForEach(UniversalScope.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                if let author {
                    HStack {
                        Text("Работы: \(author.name)").font(.headline)
                        Spacer()
                        Button("Сменить автора") { self.author = nil; focused = true }
                    }
                }
            }
            .padding(20)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    if emptyQuery {
                        Text(mode == .notes ? "Поиск по сохранённым закладкам, выделениям и заметкам." :
                             mode == .library ? "Поиск в избранном, истории, закреплённых и известных скачанных тайтлах." :
                             "Введите название или имя автора. Можно использовать другую раскладку клавиатуры.")
                            .foregroundStyle(.secondary)
                        if mode.remote, scope != .hentai, !history.items.isEmpty {
                            Text("Недавние запросы").font(.headline)
                            FlowLayout(spacing: 8) {
                                ForEach(history.items, id: \.self) { term in
                                    Chip(title: term, selected: false) { query = term }
                                }
                            }
                            Button("Очистить историю") { history.clear() }
                                .buttonStyle(.link)
                        }
                    } else if vm.refining {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if mode == .notes {
                        ForEach(vm.notes) { note in noteRow(note) }
                        if vm.notes.isEmpty && !vm.searching {
                            Text("Заметки не найдены").foregroundStyle(.secondary)
                        }
                    } else if mode == .authors && author == nil {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                            ForEach(vm.people) { person in
                                Button { author = person } label: {
                                    HStack {
                                        Image(systemName: "person.crop.circle").imageScale(.large)
                                        Text(person.name).lineLimit(2)
                                        Spacer(minLength: 4)
                                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                    }
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        if vm.peopleLoading { ProgressView() }
                        if let error = vm.peopleError { Text(error).foregroundStyle(.secondary) }
                        if vm.peopleMore || vm.peopleError != nil {
                            Button(vm.peopleError == nil ? "Ещё авторы" : "Повторить") {
                                Task { await vm.morePeople() }
                            }.disabled(vm.peopleLoading)
                        }
                        if vm.people.isEmpty && !vm.searching && !vm.peopleLoading && vm.peopleError == nil {
                            Text("Авторы не найдены").foregroundStyle(.secondary)
                        }
                    } else {
                        ForEach(scope.sites, id: \.key) { site in sourceSection(site) }
                    }
                }
                .padding(20)
                .frame(maxWidth: 1200, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .background(AppBackground())
        .task(id: request) {
            vm.invalidate()
            try? await Task.sleep(nanoseconds: 320_000_000)
            guard !Task.isCancelled else { return }
            await vm.search(query, scope: scope, mode: mode, author: author)
        }
        .onChange(of: mode) { _, value in if value != .authors { author = nil } }
        .onChange(of: query) { _, _ in author = nil }
        .onAppear { focused = true }
        .onDisappear { vm.invalidate() }
    }

    private func sourceSection(_ site: LibSite) -> some View {
        let hits = vm.results(site: site)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(site.title).font(.headline)
                Text("\(hits.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                if vm.isLoading(site) { ProgressView().controlSize(.small) }
            }
            if let used = vm.queryUsed(site), UniversalSearchPolicy.normalize(used) != UniversalSearchPolicy.normalize(query), author == nil {
                Text("Дополнительный запрос: \(used)").font(.caption).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                ForEach(hits) { hit in
                    Button { select(hit) } label: { titleRow(hit) }
                        .buttonStyle(.plain)
                        .help(hit.anime.displayTitle)
                }
            }
            if let error = vm.error(site) {
                Text(error).foregroundStyle(.secondary)
            } else if hits.isEmpty && !vm.isLoading(site) && !vm.searching {
                Text("Нет совпадений").foregroundStyle(.secondary)
            }
            if vm.hasMore(site) || vm.error(site) != nil {
                Button(vm.error(site) == nil ? "Показать ещё" : "Повторить") {
                    Task { await vm.loadMore(site, author: author) }
                }
                .disabled(vm.isLoading(site))
            }
        }
    }

    private func titleRow(_ hit: UniversalTitle) -> some View {
        HStack(spacing: 12) {
            RemoteImage(url: hit.anime.posterURL, maxPixel: 200, referer: hit.site.referer)
                .frame(width: 55, height: 82)
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(hit.anime.cardTitle).font(.headline).lineLimit(2)
                let meta = [hit.anime.type?.title, CatalogFilterPolicy.releaseYear(hit.anime.releaseDateString).map(String.init)]
                    .compactMap { $0 }.joined(separator: " · ")
                if !meta.isEmpty { Text(meta).font(.caption).foregroundStyle(.secondary) }
                if hit.downloaded {
                    SwiftUI.Label("Скачано", systemImage: "arrow.down.circle.fill").font(.caption).foregroundStyle(.secondary)
                } else if hit.local {
                    SwiftUI.Label("В библиотеке", systemImage: "books.vertical").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }

    private func noteRow(_ note: UniversalNote) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(note.displayTitle).font(.headline)
                Spacer()
                Text(note.site.title).font(.caption).foregroundStyle(.secondary)
            }
            Text(note.chapter).font(.caption).foregroundStyle(.secondary)
            if !note.snippet.isEmpty { Text(note.snippet).foregroundStyle(.secondary).textSelection(.enabled) }
            if !note.note.isEmpty { Text(note.note).textSelection(.enabled) }
            if let title = note.title {
                Button("Открыть тайтл") { select(title) }.buttonStyle(.link)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }
}

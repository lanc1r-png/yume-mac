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

// MARK: - Catalog
@MainActor
final class CatalogViewModel: ObservableObject {
    @Published var items: [Anime] = []
    @Published var filter = CatalogFilter()
    let networkSite = LibSite.current
    private var displayedFilter: CatalogFilter?
    var hasCurrentResults: Bool { displayedFilter == filter && error == nil }
    private var activeFilter: CatalogFilter?
    var canLoadMore: Bool { hasNext && !isLoading && activeFilter == filter }
    var showsCurrentItems: Bool { displayedFilter == filter }
    var showsCurrentError: Bool { activeFilter == filter && error != nil }
    @Published var isLoading = false
    @Published var error: String?
    @Published var options = FilterOptions()
    @Published var optionsLoading = false

    private var page = 1
    private var hasNext = true
    private var generation = 0
    private(set) var loadedQuery = ""
    /// id недавно добавленных тайтлов: нужны только для пометок в списке «Последние обновления»
    @Published private(set) var newIDs: Set<Int> = []
    private var newIDsLoaded = false

    var showsUpdateMarks: Bool { networkSite.isBook && filter.sortBy == .lastEpisode }

    func loadNewIDs() async {
        guard showsUpdateMarks, !newIDsLoaded else { return }
        newIDsLoaded = true
        var f = CatalogFilter()
        f.sortBy = .newest
        var ids = Set<Int>()
        for pg in 1...3 {
            guard let r = try? await RequestGate.inBackground({
                try await AnimelibAPI.shared.catalog(filter: f, page: pg, site: networkSite)
            }) else { break }
            ids.formUnion(r.items.map { $0.id })
            if !r.hasNext { break }
        }
        newIDs = ids
    }

    func reload() async {
        generation += 1
        loadedQuery = filter.query
        activeFilter = filter
        page = 1; hasNext = true; error = nil
        if displayedFilter != filter { items = [] }
        isLoading = false
        await loadMore()
    }

    func loadMore() async {
        guard hasNext, !isLoading, activeFilter == filter else { return }
        isLoading = true
        let gen = generation
        let requestedFilter = filter
        let requestedPage = page
        error = nil
        defer { if gen == generation { isLoading = false } }
        do {
            let r: (items: [Anime], hasNext: Bool, next: Int)
            if requestedFilter.sortBy == .rating {
                r = try await AnimelibAPI.shared.catalogRated(filter: requestedFilter, startPage: requestedPage, site: networkSite)
            } else {
                let x = try await AnimelibAPI.shared.catalog(filter: requestedFilter, page: requestedPage, site: networkSite)
                r = (x.items, x.hasNext, requestedPage + 1)
            }
            guard gen == generation, !Task.isCancelled, filter == requestedFilter else { return }
            if requestedPage == 1 { items = []; displayedFilter = requestedFilter }
            var known = Set(items.map(\.id))
            let fresh = r.items.filter { known.insert($0.id).inserted }
            items += fresh
            ImageLoader.prefetch(fresh.compactMap { $0.posterURL ?? $0.imageURL }, maxPixel: 520, referer: networkSite.referer)
            hasNext = r.hasNext
            page = r.next
        } catch {
            guard gen == generation, !Task.isCancelled, filter == requestedFilter else { return }
            self.error = error.localizedDescription
        }
    }

    func toggle(_ kp: WritableKeyPath<CatalogFilter, Set<Int>>, _ id: Int) {
        if filter[keyPath: kp].contains(id) {
            filter[keyPath: kp].remove(id)
        } else {
            filter[keyPath: kp].insert(id)
        }
    }

    func resetFilters() {
        filter.genres = []; filter.tags = []; filter.types = []; filter.statuses = []
        filter.yearFrom = nil; filter.yearTo = nil
    }

    func loadOptionsIfNeeded(force: Bool = false) async {
        guard !optionsLoading, force || options.isEmpty else { return }
        optionsLoading = true
        let loaded = await AnimelibAPI.shared.filterOptions(site: networkSite)
        if !loaded.genres.isEmpty { options.genres = loaded.genres }
        if !loaded.tags.isEmpty { options.tags = loaded.tags }
        if !loaded.types.isEmpty { options.types = loaded.types }
        if !loaded.statuses.isEmpty { options.statuses = loaded.statuses }
        optionsLoading = false
    }
}

struct SearchBar: View {
    @Binding var text: String
    var onSubmit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Поиск по названию", text: $text)
                .submitLabel(.search)
                .onSubmit(onSubmit)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !text.isEmpty {
                Button {
                    text = ""
                    onSubmit()
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("Очистить запрос")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassShape(Capsule())
    }
}

struct OptionBlock: View {
    let title: String
    let items: [NamedItem]
    let keyPath: WritableKeyPath<CatalogFilter, Set<Int>>
    @Binding var draft: CatalogFilter

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.headline)
                FlowLayout(spacing: 8) {
                    ForEach(items, id: \.id) { item in
                        Chip(title: item.title,
                             selected: item.id.map { draft[keyPath: keyPath].contains($0) } ?? false) {
                            if let id = item.id {
                                if draft[keyPath: keyPath].contains(id) { draft[keyPath: keyPath].remove(id) }
                                else { draft[keyPath: keyPath].insert(id) }
                            }
                        }
                    }
                }
            }
        }
    }
}

struct FilterSheet: View {
    @ObservedObject var vm: CatalogViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: CatalogFilter
    @State private var from: String
    @State private var to: String

    init(vm: CatalogViewModel) {
        self.vm = vm
        _draft = State(initialValue: vm.filter)
        _from = State(initialValue: vm.filter.yearFrom.map(String.init) ?? "")
        _to = State(initialValue: vm.filter.yearTo.map(String.init) ?? "")
    }

    private var validYears: Bool { CatalogFilterPolicy.validInput(from: from, to: to) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Фильтры каталога").font(.title2.bold())
                Spacer()
                Button("Отмена") { dismiss() }.macDialogCancel { dismiss() }
            }
            .padding(18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Сортировка").font(.headline)
                        FlowLayout(spacing: 8) {
                            ForEach(CatalogFilter.SortOption.allCases) { opt in
                                Chip(title: opt.label(vm.networkSite.isBook), selected: draft.sortBy == opt) {
                                    draft.sortBy = opt
                                }
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Год выпуска").font(.headline)
                        HStack(spacing: 12) {
                            TextField("От", text: $from).textFieldStyle(.roundedBorder)
                                .accessibilityLabel("Год выпуска от").frame(maxWidth: 140)
                            Text("—").foregroundStyle(.secondary)
                            TextField("До", text: $to).textFieldStyle(.roundedBorder)
                                .accessibilityLabel("Год выпуска до").frame(maxWidth: 140)
                            Button("Любой год") { from = ""; to = "" }.buttonStyle(.link)
                        }
                        let year = Calendar.current.component(.year, from: Date())
                        FlowLayout(spacing: 8) {
                            ForEach([year, year - 1, year - 2], id: \.self) { y in
                                Chip(title: String(y), selected: from == String(y) && to == String(y)) {
                                    from = String(y); to = String(y)
                                }
                            }
                        }
                        if !validYears {
                            Text("Введите четырёхзначные годы: от 1800 до \(CatalogFilterPolicy.maxYear), начало не позже конца.")
                                .font(.caption).foregroundStyle(.red)
                        } else {
                            Text("Можно указать одну границу. Тайтлы без известного года не показываются при фильтрации.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if vm.optionsLoading {
                        HStack { ProgressView(); Text("Загружаю жанры и теги…").foregroundStyle(.secondary) }
                    } else if vm.options.isEmpty {
                        Button("Повторить загрузку жанров и тегов") { Task { await vm.loadOptionsIfNeeded(force: true) } }
                    }
                    OptionBlock(title: "Тип", items: vm.options.types, keyPath: \.types, draft: $draft)
                    OptionBlock(title: "Статус", items: vm.options.statuses, keyPath: \.statuses, draft: $draft)
                    OptionBlock(title: "Жанры", items: vm.options.genres, keyPath: \.genres, draft: $draft)
                    OptionBlock(title: "Теги", items: vm.options.tags, keyPath: \.tags, draft: $draft)
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Button("Сбросить фильтры") {
                    draft.genres = []; draft.tags = []; draft.types = []; draft.statuses = []
                    from = ""; to = ""
                }
                Spacer()
                Button("Показать") {
                    draft.yearFrom = CatalogFilterPolicy.parseInput(from)
                    draft.yearTo = CatalogFilterPolicy.parseInput(to)
                    vm.filter = draft
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!validYears)
            }
            .padding(18)
        }
        .background(AppBackground())
        .task { await vm.loadOptionsIfNeeded() }
    }
}

struct CatalogView: View {
    @ObservedObject private var favMeta = FavMetaStore.shared
    /// Статус тайтла из твоих списков — показываем маленьким значком на обложке
    private func favStatus(_ a: Anime) -> ListStatus? {
        FavoritesStore.current.contains(a) ? favMeta.status(a) : nil
    }
    @StateObject private var vm = CatalogViewModel()
    @ObservedObject private var router = AppRouter.shared
    @State private var showFilters = false
    @State private var showSize = false
    @ObservedObject private var searches = SearchHistory.shared
    @State private var randomTarget: Anime?
    @State private var showRandom = false
    @State private var searchDestination: SearchTitleDestination?
    @State private var searchOpen = false
    @State private var rolling = false
    @AppStorage("catalog.cardSize") private var cardSize = 150.0
    @Environment(\.yumeAccentHex) private var accentHex
    private var columns: [GridItem] {
        let size = min(max(cardSize, 110), 300)
        return [GridItem(.adaptive(minimum: size, maximum: size + 72), spacing: 16, alignment: .top)]
    }

    private func consumeSearchDestination() {
        guard let target = router.pendingSearchTitle, target.site == vm.networkSite,
              target.site == LibSite.current else { return }
        router.pendingSearchTitle = nil
        searchDestination = target
        searchOpen = true
    }

    private func applyPendingCatalogRequest() {
        var changed = false
        if let q = router.pendingQuery { vm.filter.query = q; router.pendingQuery = nil; changed = true }
        if let so = router.pendingSort { vm.filter.sortBy = so; router.pendingSort = nil; changed = true }
        if let g = router.pendingGenres, let t = router.pendingTags {
            vm.filter.genres = g; vm.filter.tags = t; vm.filter.types = []; vm.filter.statuses = []
            router.pendingGenres = nil; router.pendingTags = nil; changed = true
        }
        if changed && vm.hasCurrentResults { Task { await vm.reload() } }
    }

    private func roll() {
        guard !rolling else { return }
        rolling = true
        Haptics.tap()
        let filter = vm.filter
        let site = vm.networkSite
        Task { @MainActor in
            var pick: Anime?
            for _ in 0..<3 where pick == nil {
                if let r = try? await AnimelibAPI.shared.catalog(filter: filter, page: Int.random(in: 1...25), site: site) {
                    pick = r.items.randomElement()
                }
            }
            if pick == nil, let r = try? await AnimelibAPI.shared.catalog(filter: filter, page: 1, site: site) {
                pick = r.items.randomElement()
            }
            rolling = false
            if let a = pick, LibSite.current == site {
                randomTarget = a
                showRandom = true
                Haptics.success()
            }
        }
    }

    @ViewBuilder
    private var randomDestination: some View {
        if let a = randomTarget {
            if LibSite.current.isBook { NovelDetailView(novel: Novel(a)) } else { DetailView(anime: a) }
        }
    }

    private func toolPill(_ icon: String, _ title: String, accent: Bool = false) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(title)
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(accent ? (AccentContrast.usesDarkText(accentHex) ? Color.black : Color.white) : Color.primary)
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background {
            if accent { Capsule().fill(Theme.accent) } else { Capsule().fill(Color.clear).glassShape(Capsule()) }
        }
    }

    private var randomButton: some View {
        Button { roll() } label: {
            if rolling {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Случайное") }
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 14).frame(height: 34)
                    .glassShape(Capsule())
            } else {
                toolPill("dice.fill", "Случайное")
            }
        }
        .buttonStyle(.pressable)
        .help("Случайный тайтл с учётом фильтров")
    }

    private var sizeButton: some View {
        Button { showSize = true } label: { toolPill("square.grid.2x2", "Размер") }
            .buttonStyle(.pressable)
            .help("Размер обложек")
            .popover(isPresented: $showSize, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Размер обложек").font(.headline)
                    Slider(value: $cardSize, in: 110...300, step: 10)
                        .frame(width: 240)
                }
                .padding(16)
            }
    }

    private var filterButton: some View {
        Button { showFilters = true } label: {
            toolPill("slider.horizontal.3", vm.filter.activeCount > 0 ? "Фильтры · \(vm.filter.activeCount)" : "Фильтры",
                     accent: vm.filter.activeCount > 0)
        }
        .buttonStyle(.pressable)
        .keyboardShortcut("f", modifiers: [.command, .shift])
        .help("Фильтры каталога (⇧⌘F)")
    }

    private var catalogSearch: some View {
        SearchBar(text: $vm.filter.query) { searches.add(vm.filter.query) }
            .frame(minWidth: 160, idealWidth: 280, maxWidth: 440)
    }

    private var tools: some View {
        HStack(spacing: 8) {
            Picker("Сортировка", selection: $vm.filter.sortBy) {
                ForEach(CatalogFilter.SortOption.allCases) { option in
                    Text(option.label(vm.networkSite.isBook)).tag(option)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .help("Сортировка")
            .fixedSize()
            sizeButton
            filterButton
            randomButton
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Каталог · \(vm.networkSite.title)").font(.title2.bold())
            ViewThatFits(in: .horizontal) {
                HStack { catalogSearch; Spacer(minLength: 10); tools }
                VStack(alignment: .leading, spacing: 10) { catalogSearch; tools }
            }
            if vm.filter.activeCount > 0 {
                HStack(spacing: 8) {
                    Text("Фильтры: \(vm.filter.activeCount)").font(.caption).foregroundStyle(.secondary)
                    if vm.filter.hasYear {
                        Chip(title: vm.filter.yearLabel + " ×", selected: true) {
                            vm.filter.yearFrom = nil; vm.filter.yearTo = nil
                        }
                    }
                    Button("Сбросить") { vm.resetFilters() }.buttonStyle(.link)
                }
            } else if vm.filter.query.isEmpty && !searches.items.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(searches.items, id: \.self) { term in
                            Chip(title: term, selected: false) { vm.filter.query = term }
                        }
                        Button { searches.clear() } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Очистить историю поиска")
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                Divider()
                ScrollViewReader { reader in
                    ScrollView {
                        Color.clear.frame(height: 1).id("catalog-top")
                        if let e = vm.error, vm.showsCurrentError {
                            VStack(spacing: 12) {
                                Text(e).multilineTextAlignment(.center).foregroundStyle(.secondary)
                                Button("Повторить") { Task { await vm.reload() } }
                            }
                            .padding(18)
                        }
                        if vm.items.isEmpty && !vm.isLoading && vm.error == nil && vm.hasCurrentResults {
                            Text("Ничего не найдено").foregroundStyle(.secondary).padding(.top, 40)
                        }
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                            ForEach(vm.showsCurrentItems ? vm.items : []) { anime in
                                TitleLink(anime: anime) {
                                    AnimeCard(anime: anime, status: favStatus(anime),
                                        mark: vm.showsUpdateMarks ? (vm.newIDs.contains(anime.id) ? "НОВОЕ" : "НОВАЯ ГЛАВА") : nil,
                                        subtitle: CatalogFilterPolicy.releaseYear(anime.releaseDateString).map(String.init))
                                }
                                .buttonStyle(.pressable)
                                .onAppear {
                                    if vm.items.suffix(4).contains(where: { $0.id == anime.id }), vm.error == nil {
                                        Task { await vm.loadMore() }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        if vm.isLoading || (!vm.showsCurrentItems && !vm.showsCurrentError) { ProgressView().padding() }
                        else if vm.canLoadMore && vm.error == nil {
                            Button("Показать ещё") { Task { await vm.loadMore() } }.padding(16)
                        }
                    }
                    .onChange(of: vm.filter) { _, _ in reader.scrollTo("catalog-top", anchor: .top) }
                }
                .refreshable { await RequestGate.$refreshMetadata.withValue(true) { await vm.reload() } }
            }
            .background(AppBackground())
            .navigationDestination(for: Anime.self) { DetailView(anime: $0).macPushed() }
            .navigationDestination(for: Novel.self) { NovelDetailView(novel: $0).macPushed(980) }
            .navigationDestination(isPresented: $showRandom) { randomDestination }
            .navigationDestination(isPresented: $searchOpen) {
                if let target = searchDestination {
                    Group {
                        if target.site.isBook { NovelDetailView(novel: Novel(target.anime)).macPushed(980) }
                        else { DetailView(anime: target.anime).macPushed() }
                    }.id(target.id)
                }
            }
            .macSheet(isPresented: $showFilters, size: .wide, showsClose: false) { FilterSheet(vm: vm) }
            .task(id: vm.filter) {
                if vm.hasCurrentResults { return }
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled, !vm.hasCurrentResults else { return }
                await vm.reload()
                if !Task.isCancelled { await vm.loadNewIDs() }
            }
            .task { await SiteListSync.syncIfDue() }
            .onAppear { applyPendingCatalogRequest(); consumeSearchDestination() }
            .onChange(of: router.catalogRequestID) { _, _ in applyPendingCatalogRequest() }
            .onChange(of: router.pendingSearchTitle?.id) { _, _ in consumeSearchDestination() }
        }
    }
}

struct AnimeCard: View {
    let anime: Anime
    /// Статус, если тайтл есть в твоих списках (значок слева сверху)
    var status: ListStatus? = nil
    /// Пометка в правом верхнем углу («НОВОЕ» / «НОВАЯ ГЛАВА») — только в списке по последним обновлениям
    var mark: String? = nil
    /// В «Избранном» рейтинг не нужен — вместо него прогресс и где остановился
    var showRating = true
    var subtitle: String? = nil
    var progress: Double? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RemoteImage(url: anime.posterURL ?? anime.imageURL, maxPixel: 800)
                .aspectRatio(2/3, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: MacDesign.posterRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: MacDesign.posterRadius, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.5))
                .overlay(alignment: .topTrailing) {
                    if let mark { UpdateMark(text: mark) }
                }
                .overlay(alignment: .topLeading) {
                    if let status { StatusBadge(status: status, book: LibSite.current.isBook) }
                }
                .overlay(alignment: .bottomLeading) {
                    if showRating, let r = anime.rateAvg { RatingBadge(text: r, compact: true).padding(7) }
                }
            if let progress = MacDesign.progress(progress) {
                // тонкая полоска прогресса под обложкой
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.12))
                        Capsule().fill(LinearGradient(colors: [Theme.accent, Theme.accent2], startPoint: .leading, endPoint: .trailing))
                            .frame(width: g.size.width * progress)
                    }
                }
                .frame(height: 3)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Позиция")
                .accessibilityValue("\(Int(progress * 100))%")
                .padding(.horizontal, 4)
                .padding(.top, -2)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(anime.cardTitle)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
    }
}

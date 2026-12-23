import SwiftUI

private extension LibraryPreset {
    var title: String {
        switch self {
        case .new: return "Новые главы и серии"
        case .resume: return "Пора продолжить"
        case .nearEnd: return "Почти закончено"
        case .offline: return "Доступно офлайн"
        case .reread: return "Повторное чтение и просмотр"
        }
    }
    var icon: String {
        switch self {
        case .new: return "sparkles"
        case .resume: return "clock"
        case .nearEnd: return "checkmark.circle"
        case .offline: return "arrow.down.circle"
        case .reread: return "repeat"
        }
    }
}

private enum LibrarySelection: Hashable {
    case all, collection(UUID), preset(LibraryPreset)
}

/// A Mac-native two-pane local library. Selection is restricted to the currently visible site and results.
@MainActor
struct MacLibraryView: View {
    let site: LibSite
    @ObservedObject private var favorites: FavoritesStore
    @ObservedObject private var history: HistoryStore
    @ObservedObject private var store = LibraryCollectionsStore.shared
    @ObservedObject private var meta = FavMetaStore.shared
    @ObservedObject private var read = ReadStore.shared
    @ObservedObject private var manga = OfflineStore.manga
    @ObservedObject private var ranobe = OfflineStore.shared
    @State private var choice: LibrarySelection? = .all
    @State private var selected = Set<Int>()
    @State private var query = ""
    @State private var editor: LibraryCollection?
    @State private var personal: Anime?
    @State private var removing: LibraryCollection?
    @State private var tagText = ""
    @State private var addTag = false
    @State private var opening: Anime?
    @State private var openTitle = false

    init(site: LibSite) {
        self.site = site
        _favorites = ObservedObject(wrappedValue: FavoritesStore.store(for: site))
        _history = ObservedObject(wrappedValue: site.isHentai ? .hentai : site.isManga ? .manga : site.isRanobe ? .novels : .shared)
    }

    private var titles: [Anime] {
        var seen = Set<Int>()
        return favorites.items.filter { seen.insert($0.id).inserted }
    }
    private var collection: LibraryCollection? {
        guard case let .collection(id)? = choice else { return nil }
        return store.collections(site: site).first { $0.id == id }
    }
    private var presets: [LibraryPreset] {
        LibraryPreset.allCases.filter { site.isBook || ($0 != .nearEnd && $0 != .offline) }
    }
    private var heading: String {
        if let collection { return collection.name }
        if case let .preset(p)? = choice { return p.title }
        return "Все тайтлы"
    }

    private func factsFor(_ titles: [Anime]) -> [Int: LibraryFacts] {
        let offline = store.downloadedIDs(site: site, titles: titles)
        let dates = history.items.reduce(into: [Int: Date]()) { out, item in
            out[item.anime.id] = max(out[item.anime.id] ?? .distantPast, item.updated)
        }
        return Dictionary(uniqueKeysWithValues: titles.map { a in
            (a.id, store.facts(a, site: site, lastOpened: dates[a.id], meta: meta, read: read,
                               downloaded: offline.contains(a.id)))
        })
    }

    private func inCollection(_ collection: LibraryCollection, anime: Anime, facts: LibraryFacts?) -> Bool {
        if let rule = collection.rule { return facts.map { rule.matches($0) } ?? false }
        return collection.members.contains(anime.id)
    }

    private func matches(_ item: Anime, facts: LibraryFacts?) -> Bool {
        if let collection, !inCollection(collection, anime: item, facts: facts) { return false }
        if case let .preset(p)? = choice, !(facts.map { p.matches($0) } ?? false) { return false }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return true }
        return (facts?.title ?? item.displayTitle).localizedStandardContains(term)
            || (facts?.personalTags.contains { $0.localizedStandardContains(term) } ?? false)
    }

    var body: some View {
        let all = titles
        let facts = factsFor(all)
        let visible = all.filter { matches($0, facts: facts[$0.id]) }
        let chosen = Set(visible.map(\.id)).intersection(selected)
        let one = visible.first { chosen.count == 1 && chosen.contains($0.id) }
        NavigationStack {
            HStack(spacing: 0) {
                List(selection: $choice) {
                    Section {
                        sideRow("Все тайтлы", icon: "books.vertical", count: all.count)
                            .tag(LibrarySelection.all)
                    }
                    Section("Мои коллекции") {
                        ForEach(store.collections(site: site)) { coll in
                            sideRow(coll.name, icon: coll.rule == nil ? "folder" : "slider.horizontal.3",
                                    count: all.filter { inCollection(coll, anime: $0, facts: facts[$0.id]) }.count)
                                .tag(LibrarySelection.collection(coll.id))
                                .contextMenu {
                                    Button("Изменить") { editor = coll }
                                    Button("Удалить коллекцию", role: .destructive) { removing = coll }
                                }
                        }
                    }
                    Section("Умные коллекции") {
                        ForEach(presets) { p in
                            sideRow(p.title, icon: p.icon,
                                    count: all.filter { facts[$0.id].map { p.matches($0) } ?? false }.count)
                                .tag(LibrarySelection.preset(p))
                        }
                    }
                }
                .listStyle(.sidebar)
                .frame(minWidth: 170, idealWidth: 210, maxWidth: 240)
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(heading).font(.title2.bold()).lineLimit(2)
                            Text("\(site.title) · \(visible.count) тайтлов").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if let coll = collection {
                            Button { editor = coll } label: { Image(systemName: "pencil") }
                                .accessibilityLabel("Изменить коллекцию")
                                .help("Изменить коллекцию")
                        }
                        Button { editor = LibraryCollection(site: site.key, name: "", members: chosen) } label: {
                            SwiftUI.Label("Новая", systemImage: "plus")
                        }
                        .disabled(store.error != nil)
                        .help("Создать коллекцию")
                    }
                    TextField("Поиск по названию или личным тегам", text: $query)
                        .textFieldStyle(.roundedBorder)
                    if let error = store.error {
                        Text(error).font(.caption).foregroundStyle(.orange)
                    }
                    HStack(spacing: 8) {
                        Button(chosen.count == visible.count && !visible.isEmpty ? "Снять выбор" : "Выбрать всё") {
                            selected = chosen.count == visible.count ? [] : Set(visible.map(\.id))
                        }.disabled(visible.isEmpty)
                        Text("Выбрано: \(chosen.count)").font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Menu("Действия") {
                            Menu("Локальный статус") {
                                ForEach(ListStatus.allCases, id: \.self) { status in
                                    Button(status.title(book: site.isBook)) { meta.setStatusBatch(chosen, status: status, site: site) }
                                }
                                Button("Без статуса") { meta.setStatusBatch(chosen, status: nil, site: site) }
                            }
                            Menu("Добавить в коллекцию") {
                                ForEach(store.collections(site: site).filter { $0.rule == nil }) { coll in
                                    Button(coll.name) { store.membership(coll.id, titles: chosen, add: true, site: site) }
                                }
                                Button("Новая коллекция…") { editor = LibraryCollection(site: site.key, name: "", members: chosen) }
                            }
                            Button("Добавить личные теги…") { tagText = ""; addTag = true }
                            if let collection, collection.rule == nil {
                                Button("Убрать из коллекции") { store.membership(collection.id, titles: chosen, add: false, site: site) }
                            }
                        }
                        .disabled(chosen.isEmpty || store.error != nil)
                    }
                    .help("Выбор нескольких тайтлов: ⌘-клик или Shift-клик")
                    if let one {
                        HStack {
                            Button("Открыть") { open(one) }
                            Button("Личные данные") { personal = one }
                            Spacer(minLength: 0)
                        }
                    }
                    Divider()
                    if visible.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "books.vertical").font(.largeTitle).foregroundStyle(.secondary)
                            Text("Здесь пока нет тайтлов").font(.headline)
                            Text("Добавьте тайтлы в избранное или измените фильтр.")
                                .foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(selection: $selected) {
                            ForEach(visible) { anime in
                                LibraryResultRow(anime: anime, site: site, personal: store.personal(anime.id, site: site),
                                                 status: meta.status(anime, site: site), downloaded: facts[anime.id]?.offline == true)
                                    .tag(anime.id)
                                    .contextMenu {
                                        Button("Открыть") { open(anime) }
                                        Button("Личные данные и коллекции") { personal = anime }
                                        if let coll = collection, coll.rule == nil {
                                            Button("Убрать из коллекции") { store.membership(coll.id, titles: [anime.id], add: false, site: site) }
                                        }
                                    }
                            }
                        }
                        .listStyle(.inset)
                        .scrollContentBackground(.hidden)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .background(AppBackground())
            .navigationTitle("Коллекции")
            .onChange(of: choice) { _, _ in selected = []; query = "" }
            .onChange(of: visible.map(\.id)) { _, ids in selected.formIntersection(ids) }
            .onChange(of: store.snapshot.collections) { _, _ in
                if case .collection(_)? = choice, collection == nil { choice = .all }
            }
            .sheet(item: $editor) { coll in
                MacCollectionEditor(collection: coll, titles: all, site: site).frame(minWidth: 540, idealWidth: 680, minHeight: 480, idealHeight: 650)
            }
            .sheet(item: $personal) { anime in
                LibraryTitleEditor(anime: anime, site: site).frame(minWidth: 480, idealWidth: 580, minHeight: 420)
            }
            .alert("Личные теги для выбранных", isPresented: $addTag) {
                TextField("Теги через запятую", text: $tagText)
                Button("Добавить") { store.addTag(tagText, titles: chosen, site: site) }
                Button("Отмена", role: .cancel) {}
            }
            .confirmationDialog("Удалить коллекцию?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible, presenting: removing) { coll in
                Button("Удалить", role: .destructive) { store.remove(coll.id, site: site); removing = nil }
            } message: { _ in Text("Тайтлы и личные данные останутся в библиотеке.") }
            .navigationDestination(isPresented: $openTitle) {
                if let anime = opening {
                    if site.isBook { NovelDetailView(novel: Novel(anime)).macPushed(980) }
                    else { DetailView(anime: anime).macPushed() }
                }
            }
            .navigationDestination(for: Anime.self) { DetailView(anime: $0).macPushed() }
            .navigationDestination(for: Novel.self) { NovelDetailView(novel: $0).macPushed(980) }
        }
    }

    private func open(_ anime: Anime) { opening = anime; openTitle = true }
    private func sideRow(_ title: String, icon: String, count: Int) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
            Text(title).lineLimit(2)
            Spacer(minLength: 0)
            Text(count.formatted()).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

struct LibraryResultRow: View {
    let anime: Anime
    let site: LibSite
    let personal: LibraryPersonal
    let status: ListStatus?
    var downloaded = false

    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(url: anime.posterURL, maxPixel: 180, referer: site.referer)
                .frame(width: 42, height: 63)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(anime.cardTitle).font(.headline).lineLimit(2)
                Text(status?.title(book: site.isBook) ?? "Без статуса")
                    .font(.caption).foregroundStyle(.secondary)
                if !personal.tags.isEmpty {
                    Text(personal.tags.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if downloaded { Image(systemName: "arrow.down.circle.fill").help("Есть скачанные главы").accessibilityLabel("Скачано") }
            if personal.rereading { Image(systemName: "repeat").help("Повторное чтение или просмотр").accessibilityLabel("Повтор") }
            if let rating = personal.rating {
                SwiftUI.Label("\(rating)/10", systemImage: "star.fill").font(.caption.monospacedDigit())
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

@MainActor
struct MacCollectionEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = LibraryCollectionsStore.shared
    @State private var value: LibraryCollection
    @State private var smart: Bool
    @State private var rule: LibraryRule
    @State private var from: String
    @State private var to: String
    @State private var search = ""
    let titles: [Anime]
    let site: LibSite

    init(collection: LibraryCollection, titles: [Anime], site: LibSite) {
        _value = State(initialValue: collection)
        _smart = State(initialValue: collection.rule != nil)
        _rule = State(initialValue: collection.rule ?? LibraryRule())
        _from = State(initialValue: (collection.rule?.yearFrom).map(String.init) ?? "")
        _to = State(initialValue: (collection.rule?.yearTo).map(String.init) ?? "")
        self.titles = titles; self.site = site
    }

    private var canSave: Bool {
        !LibraryCollectionPolicy.name(value.name).isEmpty && store.error == nil &&
        (!smart || CatalogFilterPolicy.validInput(from: from, to: to))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Коллекция").font(.title2.bold())
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    TextField("Название", text: $value.name).textFieldStyle(.roundedBorder)
                    Picker("Тип", selection: $smart) {
                        Text("Обычная").tag(false); Text("Умная").tag(true)
                    }.pickerStyle(.segmented)
                    if smart {
                        Text("Тайтлы автоматически попадают в коллекцию по всем выбранным условиям. Используются известные приложению данные.")
                            .font(.caption).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 10) {
                            TextField("Название содержит", text: $rule.query)
                            TextField("Жанр", text: $rule.genre)
                            TextField("Тег сайта", text: $rule.tag)
                            TextField("Личный тег", text: $rule.personalTag)
                            Picker("Статус", selection: $rule.status) {
                                Text("Любой").tag("")
                                ForEach(ListStatus.allCases, id: \.self) { Text($0.title(book: site.isBook)).tag($0.rawValue) }
                            }
                            HStack {
                                TextField("Год от", text: $from)
                                TextField("Год до", text: $to)
                            }
                            if !CatalogFilterPolicy.validInput(from: from, to: to) {
                                Text("Проверьте границы года.").foregroundStyle(.red)
                            }
                            Picker("Личная оценка от", selection: $rule.minimumRating) {
                                Text("Любая").tag(0)
                                ForEach(1...10, id: \.self) { Text(String($0)).tag($0) }
                            }
                            if site.isBook { Toggle("Есть скачанные главы", isOn: $rule.offlineOnly) }
                            Toggle("Есть новые главы или серии", isOn: $rule.newOnly)
                            Toggle("Повторное чтение или просмотр", isOn: $rule.rereadOnly)
                        }
                        .textFieldStyle(.roundedBorder)
                    } else {
                        TextField("Найти тайтл", text: $search)
                        Text("Выбрано: \(value.members.count)").font(.caption).foregroundStyle(.secondary)
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(titles.filter { search.isEmpty || $0.displayTitle.localizedStandardContains(search) }) { anime in
                                Toggle(anime.cardTitle, isOn: Binding(get: { value.members.contains(anime.id) }, set: { on in
                                    if on { value.members.insert(anime.id) } else { value.members.remove(anime.id) }
                                }))
                                .toggleStyle(.checkbox)
                            }
                        }
                    }
                    if let error = store.error { Text(error).foregroundStyle(.orange) }
                }.padding(16)
            }
            Divider()
            HStack {
                Spacer()
                Button("Сохранить") {
                    rule.yearFrom = CatalogFilterPolicy.parseInput(from)
                    rule.yearTo = CatalogFilterPolicy.parseInput(to)
                    if !site.isBook { rule.offlineOnly = false }
                    value.rule = smart ? rule : nil
                    if store.upsert(value) { dismiss() }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!canSave)
            }.padding(16)
        }
        .background(AppBackground())
    }
}

@MainActor
struct LibraryTitleEditor: View {
    let anime: Anime
    let site: LibSite
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = LibraryCollectionsStore.shared
    @ObservedObject private var favorites: FavoritesStore
    @State private var personal: LibraryPersonal
    @State private var tags: String
    @State private var rating: Int
    @State private var memberships: Set<UUID>

    init(anime: Anime, site: LibSite) {
        self.anime = anime; self.site = site
        let store = LibraryCollectionsStore.shared
        let existing = store.personal(anime.id, site: site)
        _personal = State(initialValue: existing)
        _tags = State(initialValue: existing.tags.joined(separator: ", "))
        _rating = State(initialValue: existing.rating ?? 0)
        _memberships = State(initialValue: Set(store.collections(site: site).filter {
            $0.rule == nil && $0.members.contains(anime.id)
        }.map(\.id)))
        _favorites = ObservedObject(wrappedValue: FavoritesStore.store(for: site))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Личные данные").font(.title2.bold())
            Text(anime.cardTitle).font(.headline).foregroundStyle(.secondary)
            Form {
                TextField("Теги через запятую", text: $tags)
                Picker("Личная оценка", selection: $rating) {
                    Text("Нет оценки").tag(0)
                    ForEach(1...10, id: \.self) { Text("\($0)/10").tag($0) }
                }
                Toggle("Повторное чтение или просмотр", isOn: $personal.rereading)
                Toggle("Скрыть из рекомендаций главной", isOn: $personal.hiddenFromRecommendations)
                Section("Обычные коллекции") {
                    let collections = store.collections(site: site).filter { $0.rule == nil }
                    if collections.isEmpty { Text("Создайте коллекцию в разделе «Коллекции».").foregroundStyle(.secondary) }
                    ForEach(collections) { coll in
                        Toggle(coll.name, isOn: Binding(get: { memberships.contains(coll.id) }, set: { on in
                            if on { memberships.insert(coll.id) } else { memberships.remove(coll.id) }
                        }))
                    }
                    if !memberships.isEmpty && !favorites.contains(anime) {
                        Text("При сохранении тайтл также попадёт в локальное избранное.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.formStyle(.grouped)
            if let error = store.error { Text(error).foregroundStyle(.orange) }
            HStack {
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Сохранить") {
                    personal.tags = LibraryCollectionPolicy.normalizedTags(tags)
                    personal.rating = rating == 0 ? nil : rating
                    if store.saveTitle(personal, anime: anime, site: site, memberships: memberships) { dismiss() }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(store.error != nil)
            }
        }
        .padding(16)
        .background(AppBackground())
    }
}

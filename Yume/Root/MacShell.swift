import SwiftUI

/// Native Mac split view; detail identity follows the site, not accent or sidebar visibility.
struct MacShell: View {
    @Binding var selection: Int
    @Binding var platform: String
    var newBadge: Int
    @State private var query = ""
    @State private var showUniversalSearch = false
    @State private var visibility = NavigationSplitViewVisibility.all
    @ObservedObject private var quick = QuickAccessStore.shared
    @ObservedObject private var router = AppRouter.shared
    @State private var quickOpen: QuickItem?

    private struct Item: Identifiable {
        let route: MacRoute
        let title: String
        let icon: String
        var id: Int { route.rawValue }
    }

    private var active: MacPlatform { MacNavigationPolicy.platform(platform) }
    private var route: MacRoute { MacNavigationPolicy.route(selection, platform: active) }
    private var library: [Item] {
        var items = [
            Item(route: .home, title: "Главная", icon: "house"),
            Item(route: .catalog, title: "Каталог", icon: "square.grid.2x2"),
            Item(route: .favorites, title: "Избранное", icon: "heart"),
            Item(route: .collections, title: "Коллекции", icon: "folder")
        ]
        if active.supportsDownloads {
            items.append(Item(route: .downloads, title: "Скачанное", icon: "arrow.down.circle"))
        }
        return items
    }

    private let account = [
        Item(route: .profile, title: "Профиль", icon: "person.crop.circle"),
        Item(route: .statistics, title: "Статистика", icon: "chart.bar.xaxis"),
        Item(route: .settings, title: "Настройки", icon: "gearshape")
    ]

    private var selectionOpt: Binding<Int?> {
        Binding(get: { route.rawValue }, set: {
            if let value = $0 { selection = MacNavigationPolicy.route(value, platform: active).rawValue }
        })
    }

    private var platformSelection: Binding<MacPlatform> {
        Binding(get: { active }, set: { platform = $0.rawValue })
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            List(selection: selectionOpt) {
                Section("Платформа") {
                    Picker("Платформа", selection: platformSelection) {
                        ForEach(MacPlatform.allCases) { item in
                            SwiftUI.Label(item.title, systemImage: item.icon).tag(item)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityLabel("Платформа")
                    .accessibilityValue(active.title)
                    .help("Переключить платформу")
                }
                Section("Библиотека") {
                    ForEach(library) { row($0) }
                }
                Section("Быстрый доступ") {
                    let mine = quick.items.filter { $0.site == active.rawValue }
                    if mine.isEmpty {
                        Text("Закрепите тайтл через контекстное меню.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(mine) { q in quickRow(q) }
                        .onMove { quick.move(from: $0, to: $1, site: active.rawValue) }
                }
                Section("Аккаунт") {
                    ForEach(account) { row($0) }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: MacDesign.sidebarMin,
                                            ideal: MacDesign.sidebarIdeal,
                                            max: MacDesign.sidebarMax)
            .navigationTitle("Yume")
        } detail: {
            screen(route)
                .id("\(active.rawValue):\(route.rawValue)")
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: platform, initial: true) { _, value in
            let normalized = MacNavigationPolicy.platform(value)
            if value != normalized.rawValue { platform = normalized.rawValue }
            let nextRoute = MacNavigationPolicy.route(selection, platform: normalized).rawValue
            if selection != nextRoute { selection = nextRoute }
            openPendingTitle()
        }
        .onChange(of: selection) { _, value in
            let normalized = MacNavigationPolicy.route(value, platform: active).rawValue
            if value != normalized { selection = normalized }
        }
        .onChange(of: router.pendingTitle?.id, initial: true) { _, _ in openPendingTitle() }
        .hostWindow(item: $quickOpen, frameName: "title") { q in
            NavigationStack {
                if MacNavigationPolicy.platform(q.site).supportsDownloads {
                    NovelDetailView(novel: Novel(q.anime))
                } else {
                    DetailView(anime: q.anime)
                }
            }
            .frame(minWidth: 720, minHeight: 480)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showUniversalSearch = true } label: {
                    SwiftUI.Label("Поиск", systemImage: "magnifyingglass")
                }
                .keyboardShortcut("k", modifiers: .command)
                .help("Универсальный поиск (⌘K)")
            }
        }
        .macSheet(isPresented: $showUniversalSearch, size: .wide, showsClose: false) {
            UniversalSearchView(query: $query) { hit in
                showUniversalSearch = false
                // Detail is pushed inside the main site's catalog (not an unscoped auxiliary window).
                platform = hit.site.key
                router.openSearchTitle(site: hit.site, anime: hit.anime)
            }
        }
    }

    private func openPendingTitle() {
        // At present pendingTitle is used for anime adaptations.
        guard active == .anime, MacNavigationPolicy.platform(UserDefaults.standard.string(forKey: "set.platform")) == .anime,
              let a = router.pendingTitle else { return }
        router.pendingTitle = nil
        quickOpen = QuickItem(site: active.rawValue, anime: a)
    }

    private func quickRow(_ q: QuickItem) -> some View {
        Button { quickOpen = q } label: {
            HStack(spacing: 8) {
                RemoteImage(url: q.anime.imageURL, maxPixel: 120)
                    .frame(width: 22, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .accessibilityHidden(true)
                Text(q.anime.cardTitle).lineLimit(1)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(q.anime.cardTitle)
        .contextMenu {
            Button(role: .destructive) { quick.remove(q) } label: {
                SwiftUI.Label("Убрать из быстрого доступа", systemImage: "pin.slash")
            }
        }
    }

    @ViewBuilder private func row(_ item: Item) -> some View {
        if item.route == .favorites && newBadge > 0 {
            SwiftUI.Label(item.title, systemImage: item.icon).badge(newBadge).tag(item.id)
        } else {
            SwiftUI.Label(item.title, systemImage: item.icon).tag(item.id)
        }
    }

    @ViewBuilder private func screen(_ route: MacRoute) -> some View {
        switch route {
        case .home: HomeView()
        case .catalog: CatalogView()
        case .favorites: FavoritesView()
        case .profile: ProfileView()
        case .settings: SettingsView()
        case .downloads: NavigationStack { OfflineLibraryView() }
        case .collections: MacLibraryView(site: LibSite.current)
        case .statistics: StatsView()
        }
    }
}

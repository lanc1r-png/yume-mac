import SwiftUI
import AVKit
import AVFoundation
import Foundation
import WebKit
import Security
import Network
import Combine
import ImageIO
import YumeCore
import CoreImage
import UniformTypeIdentifiers
import PhotosUI
#if os(macOS)
import AppKit
#endif

// MARK: - Главная
@MainActor
final class HomeViewModel: ObservableObject {
    private let networkSite = LibSite.current
    @Published var fresh: [Anime] = []
    @Published var popular: [Anime] = []
    @Published var newest: [Anime] = []
    @Published var top: [Anime] = []
    @Published var isLoading = false
    @Published private(set) var hasLoaded = false
    @Published var loadingMore = false
    @Published var error: String?
    private var popularPage = 1
    private var popularHasNext = true

    var canLoadMorePopular: Bool { popularHasNext && !popular.isEmpty }

    private func fetch(_ sort: CatalogFilter.SortOption, page: Int = 1) async -> (items: [Anime], hasNext: Bool)? {
        var f = CatalogFilter()
        f.sortBy = sort
        if sort == .rating {
            // Previous day-long snapshots were not account-scoped; use the engine's short private cache.
            guard let r = try? await RequestGate.inBackground({
                try await AnimelibAPI.shared.catalogRated(filter: f, startPage: page, site: networkSite)
            }) else { return nil }
            return (r.items, r.hasNext)
        }
        return try? await AnimelibAPI.shared.catalog(filter: f, page: page, site: networkSite)
    }

    func load(force: Bool = false) async {
        guard !isLoading else { return }
        if !force && !fresh.isEmpty { return }
        isLoading = true
        defer { isLoading = false }
        func uniq(_ l: [Anime]) -> [Anime] { var seen = Set<Int>(); return l.filter { seen.insert($0.id).inserted } }
        // Каждая лента показывается, как только пришла: «Лучшее по рейтингу» перебирает много страниц
        // и раньше задерживало весь экран.
        enum Part { case fresh, popular, newest, top }
        var received = 0
        await withTaskGroup(of: (Part, (items: [Anime], hasNext: Bool)?).self) { group in
            group.addTask { (.fresh, await self.fetch(.lastEpisode)) }
            group.addTask { (.popular, await self.fetch(.views)) }
            group.addTask { (.newest, await self.fetch(.newest)) }
            group.addTask { (.top, await self.fetch(.rating)) }
            for await (part, res) in group {
                guard !Task.isCancelled, let r = res else { continue }
                received += 1
                let list = uniq(r.items)
                switch part {
                case .fresh: fresh = list
                case .popular: popular = list; popularPage = 1; popularHasNext = r.hasNext
                case .newest: newest = list
                case .top: top = list
                }
                // Match the exact cache keys of the visible desktop cards.
                // Keep speculative loads bounded to the initial row / compact ranking.
                switch part {
                case .fresh, .newest:
                    ImageLoader.prefetch(list.prefix(7).compactMap { $0.posterURL ?? $0.imageURL },
                                         maxPixel: 600, referer: networkSite.referer)
                case .popular, .top:
                    ImageLoader.prefetch(list.prefix(5).compactMap { $0.posterURL ?? $0.imageURL },
                                         maxPixel: 300, referer: networkSite.referer)
                }
            }
        }
        guard !Task.isCancelled else { return }
        hasLoaded = true
        if received == 4 {
            error = nil
        } else if received > 0 {
            error = "Часть разделов не загрузилась. Уже загруженные данные сохранены."
        } else {
            error = RateLimitState.shared.until != nil
                ? "API временно ограничил запросы. Повторите после окончания паузы."
                : "Не удалось загрузить данные. Проверьте соединение."
        }
    }

    func morePopular() async {
        guard !loadingMore, popularHasNext else { return }
        loadingMore = true
        defer { loadingMore = false }
        if let r = await fetch(.views, page: popularPage + 1) {
            let known = Set(popular.map { $0.id })
            popular += r.items.filter { !known.contains($0.id) }
            popularPage += 1
            popularHasNext = r.hasNext && !r.items.isEmpty
        } else {
            popularHasNext = false
        }
    }
}

struct ProfileScrollKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

extension View {
    /// Мягкое размытие под часами: содержимое уезжает под строку состояния, как в системных приложениях
    func statusBarBlur(opacity: Double = 1) -> some View {
        overlay(alignment: .top) {
            GeometryReader { g in
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .frame(height: g.safeAreaInsets.top + 14)
                    .mask(LinearGradient(stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.75),
                        .init(color: .clear, location: 1)
                    ], startPoint: .top, endPoint: .bottom))
            }
            .ignoresSafeArea(edges: .top)
            .opacity(opacity)
            .allowsHitTesting(false)
        }
    }
}

struct TopBlur: View {
    let inset: CGFloat
    var body: some View {
        Rectangle()
            .fill(.ultraThinMaterial)
            .frame(height: inset + 14)
            .mask(LinearGradient(stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: 0.75),
                .init(color: .clear, location: 1)
            ], startPoint: .top, endPoint: .bottom))
            .allowsHitTesting(false)
            .offset(y: -inset)
    }
}

struct SectionHeader: View {
    let title: String
    var action: (() -> Void)? = nil
    var actionTitle: String? = nil
    var inset: CGFloat = 28

    var body: some View {
        HStack {
            if let action, actionTitle == nil {
                Button(action: action) {
                    HStack(spacing: 4) {
                        Text(title).font(.title3.bold())
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Theme.accent)
                    }
                }
                .buttonStyle(.pressable)
            } else {
                Text(title).font(.title3.bold())
            }
            Spacer()
            if let action, let t = actionTitle {
                Button(t, action: action).font(.footnote).foregroundStyle(Theme.accent)
            }
        }
        .padding(.horizontal, inset)
    }
}

/// Компактная иконка-пометка на обложке: «НОВОЕ» — искра, «НОВАЯ ГЛАВА» — плюс главы. Почти не закрывает обложку.
struct UpdateMark: View {
    let text: String
    private var isNew: Bool { text == "НОВОЕ" }
    var body: some View {
        Image(systemName: isNew ? "sparkles" : "plus")
            .font(.system(size: 11, weight: .heavy))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background {
                if isNew {
                    Circle().fill(LinearGradient(colors: [Theme.accent, Theme.accent2], startPoint: .topLeading, endPoint: .bottomTrailing))
                } else {
                    Circle().fill(Color.black.opacity(0.55))
                }
            }
            .overlay(Circle().stroke(Color.white.opacity(0.3), lineWidth: 0.6))
            .padding(6)
            .accessibilityLabel(text)
    }
}

/// Сколько глав/серий и когда вышла последняя — для подписи в «Свежих главах». Один запрос на тайтл, с кэшем.
@MainActor
final class FreshInfo: ObservableObject {
    static let shared = FreshInfo()
    @Published private(set) var items: [String: (count: Int?, date: Date?)] = [:]
    private var loading = Set<String>()
    private func key(_ a: Anime, site: LibSite) -> String { "\(site.key)-\(a.id)" }
    func get(_ a: Anime, site: LibSite = LibSite.current) -> (count: Int?, date: Date?)? { items[key(a, site: site)] }
    private struct Saved: Codable { var count: Int?; var date: Date?; var at: Date }
    private var disk: [String: Saved] = {
        guard let d = UserDefaults.standard.data(forKey: "freshinfo.v1"),
              let v = try? JSONDecoder().decode([String: Saved].self, from: d) else { return [:] }
        return v.filter { Date().timeIntervalSince($0.value.at) < 86400 }
    }()

    func load(_ a: Anime, site: LibSite = LibSite.current) async {
        let k = key(a, site: site)
        guard items[k] == nil, !loading.contains(k) else { return }
        if let s = disk[k], Date().timeIntervalSince(s.at) < 86400 {
            items[k] = (s.count, s.date)
            return
        }
        loading.insert(k)
        let r = await RequestGate.inBackground { await AnimelibAPI.shared.updateInfo(slug: a.slugUrl, site: site) }
        loading.remove(k)
        guard !Task.isCancelled else { return }
        let v = (count: r.count, date: r.date.flatMap(parseLibDate))
        items[k] = v
        if v.count != nil || v.date != nil {
            disk[k] = Saved(count: v.count, date: v.date, at: Date())
            if let d = try? JSONEncoder().encode(disk) { UserDefaults.standard.set(d, forKey: "freshinfo.v1") }
        }
    }
}

struct PosterCard: View {
    let anime: Anime
    var width: CGFloat = 124
    /// Необязательная пометка в правом верхнем углу («Новое» и т. п.)
    var mark: String? = nil
    /// Подпись под названием: тип и что вышло («Манхва · 87 гл. · сегодня»)
    var showFresh = false
    @ObservedObject private var fresh = FreshInfo.shared

    private var subtitle: String {
        var parts: [String] = []
        if let t = anime.type?.title, !t.isEmpty { parts.append(t) }
        if showFresh, let f = fresh.get(anime) {
            let book = LibSite.current.isBook
            if let n = f.count, n > 0 { parts.append(book ? "\(n) гл." : "\(n) эп.") }
            if let d = f.date { parts.append(ChapterAge.ago(d)) }
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RemoteImage(url: width > 140 ? anime.posterURL : anime.imageURL, maxPixel: width > 140 ? 720 : 480)
                .frame(width: width, height: width * 1.5)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.chip, lineWidth: 1))
                .overlay(alignment: .topTrailing) {
                    if let mark { UpdateMark(text: mark) }
                }
                .overlay(alignment: .bottomLeading) {
                    if let r = anime.rateAvg { RatingBadge(text: r, compact: true).padding(6) }
                }
            Text(anime.cardTitle)
                .font(width > 140 ? .subheadline.weight(.medium) : .footnote.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(width: width, alignment: .leading)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: width, alignment: .leading)
            }
        }
        .contentShape(Rectangle())
        .task(id: anime.id) { if showFresh { await fresh.load(anime) } }
    }
}

struct AnimeRow: View {
    /// Миниатюра 62×93 pt — это 279 пикселей экрана по длинной стороне; 300 хватает без потери резкости.
    static let thumbPixels: CGFloat = 300
    let anime: Anime
    var rank: Int? = nil
    /// Лёгкий вид без плашки: обложка, название, рейтинг.
    var light = false
    /// Статус из твоих списков — маленький значок на обложке
    var status: ListStatus? = nil
    /// Показать число оценок рядом с рейтингом
    var showVotes = false

    private var subtitle: String {
        [anime.type?.title, anime.status?.title, LibSite.current.isBook ? nil : anime.episodesCount.map { "\($0) эп." }]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            if let rank {
                if light {
                    Text("\(rank)")
                        .font(.system(size: rank >= 10 ? 22 : 28, weight: .heavy, design: .rounded))
                        .foregroundStyle(rank <= 3
                                         ? AnyShapeStyle(LinearGradient(colors: [Theme.accent, Theme.accent2],
                                                                        startPoint: .top, endPoint: .bottom))
                                         : AnyShapeStyle(Color.secondary.opacity(0.55)))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: 38)
                } else {
                    Text("\(rank)")
                        .font(.headline.bold())
                        .foregroundStyle(rank <= 3 ? Theme.accent : Color.secondary)
                        .frame(width: 22)
                }
            }
            RemoteImage(url: light ? anime.posterURL : anime.imageURL, maxPixel: AnimeRow.thumbPixels)
                .frame(width: 52, height: 78)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .topLeading) {
                    if let status { StatusBadge(status: status, book: LibSite.current.isBook, size: 18) }
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(anime.cardTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if let r = anime.rateAvg {
                if light {
                    // в списке — просто звезда и цифра: капсула нужна только поверх пёстрой обложки
                    VStack(alignment: .trailing, spacing: 1) {
                        HStack(spacing: 3) {
                            Image(systemName: "star.fill").font(.caption2).foregroundStyle(Theme.accent)
                            Text(r).font(.subheadline.weight(.semibold).monospacedDigit())
                        }
                        if showVotes, let v = anime.rateVotes, v > 0 {
                            Text(fmtVotes(v)).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize()
                } else {
                    RatingBadge(text: r)
                }
            }
        }
        .padding(light ? EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0) : EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10))
        .background {
            if !light { RoundedRectangle(cornerRadius: 16).fill(Theme.card) }
        }
        .overlay(alignment: .bottom) {
            if light { Divider().opacity(0.5).padding(.leading, 50) }
        }
        .contentShape(Rectangle())
    }
}

/// Первое место списка «Сейчас смотрят/читают»: крупная карточка с размытым фоном из обложки.
struct PopularHero: View {
    let anime: Anime

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            BlurredCover(url: anime.posterURL, radius: 28, scale: 1.4)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(LinearGradient(colors: [.black.opacity(0.30), .black.opacity(0.72)],
                                        startPoint: .top, endPoint: .bottom))
            HStack(alignment: .bottom, spacing: 16) {
                RemoteImage(url: anime.posterURL, maxPixel: 720)
                    .frame(width: 112, height: 168)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                VStack(alignment: .leading, spacing: 8) {
                    Label("№1 сейчас", systemImage: "flame.fill")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .glassCapsule()
                    Text(anime.cardTitle)
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                    Text([anime.type?.title, LibSite.current.isBook ? nil : anime.episodesCount.map { "\($0) эп." }]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                    if let r = anime.rateAvg {
                        RatingBadge(text: r)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(16)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 200)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}

struct ContinueCard: View {
    let item: HistoryItem
    @ObservedObject private var progress = ProgressStore.shared

    var body: some View {
        let p = LibSite.current.isBook ? nil : progress.get(item.episodeID)
        HStack(spacing: 12) {
            RemoteImage(url: item.anime.imageURL)
                .frame(width: 44, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 5) {
                Text(item.anime.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(item.episodeTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let p, p.position > 5 {
                    Text(p.duration > 0 ? "\(formatTime(p.position)) из \(formatTime(p.duration))" : formatTime(p.position))
                        .font(.caption2)
                        .foregroundStyle(Theme.accent)
                    if p.duration > 0 {
                        ProgressView(value: min(p.position / p.duration, 1))
                            .tint(Theme.accent)
                    }
                }
                if LibSite.current.isBook, let rp = ReadPosStore.shared.get(item.anime.readKey),
                   rp.c == item.episodeID, rp.pct > 0 {
                    Text("Прочитано \(rp.pct)%").font(.caption2).foregroundStyle(Theme.accent)
                    ProgressView(value: Double(rp.pct) / 100).tint(Theme.accent)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(width: 240)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .background {
            CoverTintLayer(url: item.anime.imageURL, strength: 0.4, horizontal: true)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.5))
    }
}

/// Единая плашка рейтинга: белая звезда на тёмной капсуле, как на обложках в каталоге.
struct RatingBadge: View {
    let text: String
    /// Плотность тёмной подложки: плотная, чтобы читалась и на светлых обложках
    var opacity: Double = 0.74
    /// Маленькая — для обложек в сетке и лентах
    var compact = false
    var body: some View {
        Label(text, systemImage: "star.fill")
            .font(compact ? .caption2.bold() : .caption.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, compact ? 8 : 9).padding(.vertical, 4)
            .background(Color.black.opacity(opacity), in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.5))
    }
}

/// Размытая обложка для фона. Размытие делается один раз в фоне по маленькой картинке и кэшируется,
/// а не пересчитывается видеочипом в каждом кадре прокрутки (как `.blur`). На вид то же, заряда тратит меньше.
/// Общий контекст Core Image для размытия обложек (вне View, чтобы использовать из фоновых задач).
enum BlurContext {
    static let ci = CIContext(options: [.cacheIntermediates: false])
}

struct BlurredCover: View {
    let url: URL?
    /// Радиус в точках экрана, как у `.blur(radius:)`
    var radius: CGFloat
    var scale: CGFloat = 1
    @State private var image: UIImage?

    private static let source: CGFloat = 160

    var body: some View {
        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .scaleEffect(scale)
                        .transition(.opacity)
                }
            }
            .clipped()
            .allowsHitTesting(false)
            .task(id: url) { await load() }
    }

    private func load() async {
        guard let url else { image = nil; return }
        let key = "\(url.absoluteString)#blur\(Int(radius))" as NSString
        if let c = ImageCache.shared.object(forKey: key) { image = c; return }
        guard let src = await ImageLoader.shared.image(url, referer: LibSite.current.referer, maxPixel: Self.source) else { return }
        // Радиус в пикселях маленькой картинки: экран ~390 pt по ширине.
        let r = radius * Self.source / 390
        let out = await Task.detached(priority: .utility) { BlurredCover.blur(src, r) }.value
        guard let out else { return }
        ImageCache.store(out, key)
        withAnimation(.easeOut(duration: 0.2)) { image = out }
    }

    nonisolated private static func blur(_ img: UIImage, _ r: CGFloat) -> UIImage? {
        guard let cg = img.cgImage else { return nil }
        let input = CIImage(cgImage: cg)
        guard let f = CIFilter(name: "CIGaussianBlur") else { return nil }
        f.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        f.setValue(max(r, 1), forKey: kCIInputRadiusKey)
        guard let o = f.outputImage?.cropped(to: input.extent),
              let res = BlurContext.ci.createCGImage(o, from: input.extent) else { return nil }
        return UIImage(cgImage: res)
    }
}

struct TodayHero: View {
    let anime: Anime
    @Environment(\.colorScheme) private var scheme
    private var todayMeta: String {
        let g = (anime.genres ?? []).map { $0.title }.filter { !$0.isEmpty }.prefix(2)
        if !g.isEmpty { return g.joined(separator: " · ") }
        return [anime.status?.title, LibSite.current.isBook ? nil : anime.episodesCount.map { "\($0) эп." }]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
    /// Доминантный цвет обложки — им окрашена карточка (как в Apple Music)
    @State private var tint: Color?

    var body: some View {
        let dark = scheme == .dark
        let c = tint ?? Theme.accent
        // светлая тема: светлая пастельная карточка с тёмным текстом; тёмная — насыщенная с белым
        let pastel = Color(uiColor: Theme.mix(UIColor(c), .white, 0.78))
        let fg: Color = dark ? .white : .primary
        ZStack {
            BlurredCover(url: anime.posterURL ?? anime.imageURL, radius: 30, scale: 1.5)
            if dark {
                LinearGradient(colors: [c.opacity(0.55), c.opacity(0.8)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .allowsHitTesting(false)
                LinearGradient(colors: [.black.opacity(0), .black.opacity(0.35)], startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)
            } else {
                LinearGradient(colors: [pastel.opacity(0.86), pastel.opacity(0.94)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .allowsHitTesting(false)
            }
            HStack(spacing: 16) {
                // обложка целиком, без обрезки
                RemoteImage(url: anime.posterURL ?? anime.imageURL, maxPixel: 600)
                    .frame(width: 128, height: 192)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.18), lineWidth: 0.6))
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles")
                        Text("ВЫБОР ДНЯ").tracking(1.2)
                    }
                    .font(.caption2.weight(.heavy))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(LinearGradient(colors: [Theme.accent, Theme.accent2], startPoint: .leading, endPoint: .trailing),
                                in: Capsule())
                    Text(anime.cardTitle)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(fg)
                        .lineLimit(4)
                        .minimumScaleFactor(0.8)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 8) {
                        if let r = anime.rateAvg { RatingBadge(text: r) }
                        // вместо типа (он и так в заголовке экрана) — жанры, а если их нет — статус выпуска
                        if !todayMeta.isEmpty { Text(todayMeta).foregroundStyle(fg.opacity(0.75)).lineLimit(1) }
                    }
                    .font(.footnote.weight(.semibold))
                    Spacer(minLength: 0)
                    HStack(spacing: 8) {
                        // ▶ и для чтения: книга — это значок статуса «Читаю»
                        Image(systemName: "play.fill")
                        Text(LibSite.current.isBook ? "Читать" : "Смотреть")
                    }
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18).padding(.vertical, 9)
                    .background(LinearGradient(colors: [Theme.accent, Theme.accent2], startPoint: .leading, endPoint: .trailing), in: Capsule())
                    .shadow(color: Theme.accent.opacity(0.5), radius: 8, y: 3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 192)
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 220)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 0.6))
        .padding(.horizontal, 14)
        .task(id: anime.id) { tint = await CoverTint.color(anime.posterURL ?? anime.imageURL) }
    }
}

/// Последний тайтл крупно: прогресс и кнопка «Продолжить».
struct ContinueHero: View {
    let item: HistoryItem
    @ObservedObject private var progress = ProgressStore.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let book = LibSite.current.isBook
        let p = book ? nil : progress.get(item.episodeID)
        let rp = book ? ReadPosStore.shared.get(item.anime.readKey) : nil
        let here = rp.flatMap { $0.c == item.episodeID ? $0 : nil }
        let frac: Double? = {
            if let p, p.duration > 0, p.position > 5 { return min(p.position / p.duration, 1) }
            // манга: известно число страниц — полоска сразу; ранобэ — только с 1%, чтобы не было «0%»
            if let r = here, let total = r.n, total > 0 { return Double(min(r.p + 1, total)) / Double(total) }
            if let r = here, r.pct > 0 { return Double(min(r.pct, 100)) / 100 }
            return nil
        }()
        let progressText: String? = {
            if let r = here, let total = r.n, total > 0 { return "стр. \(min(r.p + 1, total)) из \(total)" }
            return frac.map { "\(Int($0 * 100))%" }
        }()
        HStack(spacing: 14) {
            RemoteImage(url: item.anime.posterURL ?? item.anime.imageURL, maxPixel: 480)
                .frame(width: 76, height: 114)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 8) {
                Text(item.anime.displayTitle)
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(item.episodeTitle)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Theme.accent, in: Capsule())
                    .lineLimit(1)
                if let frac {
                    HStack(spacing: 8) {
                        // тонкая полоска прогресса цветом акцента
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.12))
                                Capsule()
                                    .fill(LinearGradient(colors: [Theme.accent, Theme.accent2], startPoint: .leading, endPoint: .trailing))
                                    .frame(width: max(4, g.size.width * frac))
                            }
                        }
                        .frame(height: 4)
                        Text(progressText ?? "").font(.caption2.weight(.semibold).monospacedDigit()).foregroundStyle(Theme.accent)
                            .lineLimit(1).fixedSize()
                    }
                }
            }
            Spacer(minLength: 0)
            Image(systemName: book ? "book.fill" : "play.fill")
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 46, height: 46)
                .background(LinearGradient(colors: [Theme.accent, Theme.accent2], startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.28), lineWidth: 0.8))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 138)
        .background {
            // за стеклом — размытая обложка тайтла
            ZStack {
                BlurredCover(url: item.anime.posterURL ?? item.anime.imageURL, radius: 24, scale: 1.4)
                // тёмная тема — затемняем обложку, светлая — осветляем: текст читается на любой картинке
                if scheme == .dark {
                    Color.black.opacity(0.5)
                } else {
                    Rectangle().fill(.ultraThinMaterial)
                    Color.white.opacity(0.45)
                    // лёгкий пастельный оттенок обложки, как у «Выбора дня»
                    CoverTintLayer(url: item.anime.posterURL ?? item.anime.imageURL, strength: 0.6, horizontal: true)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 0.5))
    }
}

/// Широкая карточка: обложка слева, данные справа.
struct WideCard: View {
    let anime: Anime
    var mark: String? = nil
    @ObservedObject private var fresh = FreshInfo.shared

    private var meta: String {
        let g = (anime.genres ?? []).map { $0.title }.filter { !$0.isEmpty }.prefix(2)
        var parts: [String] = g.isEmpty ? [anime.status?.title].compactMap { $0 }.filter { !$0.isEmpty } : Array(g)
        if let n = fresh.get(anime)?.count, n > 0 { parts.append(LibSite.current.isBook ? "\(n) гл." : "\(n) эп.") }
        return parts.joined(separator: " · ")
    }
    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(url: anime.posterURL ?? anime.imageURL, maxPixel: 420)
                .frame(width: 92, height: 138)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            VStack(alignment: .leading, spacing: 6) {
                Text(anime.cardTitle)
                    .font(.subheadline.weight(.bold))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                if let t = anime.type?.title {
                    Text(t).font(.caption).foregroundStyle(.secondary)
                }
                if !meta.isEmpty {
                    Text(meta).font(.caption).foregroundStyle(Theme.accent).lineLimit(2)
                }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    if let r = anime.rateAvg { RatingBadge(text: r) }
                    if let mark {
                        Text(mark == "НОВОЕ" ? "Новое" : "Глава")
                            .font(.system(size: 11, weight: .heavy))
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .foregroundStyle(.white)
                            .background(LinearGradient(colors: [Theme.accent, Theme.accent2], startPoint: .leading, endPoint: .trailing), in: Capsule())
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: 290, height: 162)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .background {
            CoverTintLayer(url: anime.imageURL, strength: 0.35, horizontal: true)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.5))
        .task(id: anime.id) { await fresh.load(anime) }
    }
}


// MARK: - Desktop home dashboard
private struct HomeResumeSnapshot {
    var fraction: Double?
    var text: String
}

private struct HomeSurface: ViewModifier {
    var featured = false
    func body(content: Content) -> some View {
        content.macContentPanel(featured: featured)
    }
}

private struct HomeProgressLine: View {
    let snapshot: HomeResumeSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let fraction = MacDesign.progress(snapshot.fraction) {
                ProgressView(value: fraction)
                    .tint(Theme.accent)
                    .controlSize(.small)
                    .accessibilityLabel("Прогресс")
                    .accessibilityValue("\(Int(fraction * 100))%")
            }
            if !snapshot.text.isEmpty {
                Text(snapshot.text)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The featured card and the smaller history cards share the same progress
/// snapshot, computed from the actual current site's stored chapter or episode.
private struct HomeResumeFeature: View {
    let item: HistoryItem
    let site: LibSite
    let snapshot: HomeResumeSnapshot
    @Environment(\.yumeAccentHex) private var accentHex

    var body: some View {
        HStack(spacing: 16) {
            RemoteImage(url: item.anime.posterURL ?? item.anime.imageURL, maxPixel: 480, referer: site.referer)
                .frame(width: 92, height: 138)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                Text(site.isBook ? "Продолжить читать" : "Продолжить смотреть")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(item.anime.cardTitle)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(item.episodeTitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(alignment: .center, spacing: 12) {
                    HomeProgressLine(snapshot: snapshot)
                    Image(systemName: site.isBook ? "book.fill" : "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AccentContrast.usesDarkText(accentHex) ? Color.black : Color.white)
                        .frame(width: 42, height: 42)
                        .background(Color(hex: accentHex), in: Circle())
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: 182)
        .modifier(HomeSurface(featured: true))
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .help(item.anime.displayTitle + " · " + item.episodeTitle)
        .accessibilityElement(children: .combine)
    }
}

private struct HomeDailyFeature: View {
    let anime: Anime
    let site: LibSite

    private var metadata: String {
        let genres = (anime.genres ?? []).map(\.title).filter { !$0.isEmpty }.prefix(2)
        return genres.isEmpty
            ? [anime.type?.title, anime.status?.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            : genres.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 15) {
            RemoteImage(url: anime.posterURL ?? anime.imageURL, maxPixel: 480, referer: site.referer)
                .frame(width: 92, height: 138)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                Label("Выбор дня", systemImage: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(anime.cardTitle)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 6) {
                    if let rating = anime.rateAvg {
                        Label(rating, systemImage: "star.fill")
                            .font(.caption.weight(.medium))
                            .fixedSize()
                    }
                    if !metadata.isEmpty {
                        Text(metadata).font(.caption).lineLimit(1)
                    }
                }
                .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text("Подробнее").font(.subheadline.weight(.semibold))
                    Image(systemName: "arrow.right").font(.caption.weight(.semibold))
                }
                .foregroundStyle(Theme.accent)
                .padding(.top, 5)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: 182)
        .modifier(HomeSurface())
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .help(anime.displayTitle)
    }
}

private struct HomeHistoryTile: View {
    let item: HistoryItem
    let site: LibSite
    let snapshot: HomeResumeSnapshot
    let open: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Button(action: open) {
                HStack(spacing: 10) {
                    RemoteImage(url: item.anime.posterURL ?? item.anime.imageURL, maxPixel: 300, referer: site.referer)
                        .frame(width: 56, height: 84)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.anime.cardTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(item.episodeTitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        HomeProgressLine(snapshot: snapshot)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Продолжить: " + item.anime.displayTitle)
            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(Theme.chip, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Убрать из истории")
            .accessibilityLabel("Убрать \(item.anime.displayTitle) из истории")
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: 108)
        .modifier(HomeSurface())
        .contextMenu {
            Button(role: .destructive, action: remove) {
                Label("Убрать из истории", systemImage: "trash")
            }
        }
    }
}

/// Exactly one adaptive poster row per feed; the full catalog is one click
/// away. No clipped horizontal carousel or fixed oversize poster width.
private struct HomePosterTile: View {
    let anime: Anime
    let site: LibSite
    let freshFeed: Bool
    let status: ListStatus?
    @ObservedObject private var fresh = FreshInfo.shared

    private var metadata: String {
        var parts = [anime.type?.title].compactMap { $0 }.filter { !$0.isEmpty }
        if freshFeed, let details = fresh.get(anime, site: site) {
            if let count = details.count, count > 0 { parts.append(site.isBook ? "\(count) гл." : "\(count) эп.") }
            if let date = details.date { parts.append(ChapterAge.ago(date)) }
        } else if let value = anime.status?.title, !value.isEmpty {
            parts.append(value)
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RemoteImage(url: anime.posterURL ?? anime.imageURL, maxPixel: 600, referer: site.referer)
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .overlay(alignment: .bottomLeading) {
                    if let rating = anime.rateAvg { RatingBadge(text: rating, compact: true).padding(6) }
                }
                .overlay(alignment: .topTrailing) {
                    if let status { StatusBadge(status: status, book: site.isBook) }
                }
                .accessibilityHidden(true)
            Text(anime.cardTitle)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
            Text(metadata)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1, reservesSpace: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .help(metadata.isEmpty ? anime.displayTitle : anime.displayTitle + " · " + metadata)
        .task(id: "\(site.key)-\(anime.id)-\(freshFeed)") {
            if freshFeed { await fresh.load(anime, site: site) }
        }
    }
}

private struct HomeRankRow: View {
    let anime: Anime
    let site: LibSite
    let rank: Int
    let status: ListStatus?

    var body: some View {
        HStack(spacing: 10) {
            Text("\(rank)")
                .font(.system(.subheadline, design: .rounded).weight(.bold).monospacedDigit())
                .foregroundStyle(rank == 1 ? Theme.accent : Color.secondary)
                .frame(width: 20, alignment: .center)
            RemoteImage(url: anime.posterURL ?? anime.imageURL, maxPixel: 300, referer: site.referer)
                .frame(width: 36, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .topLeading) {
                    if let status { StatusBadge(status: status, book: site.isBook, size: 18) }
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(anime.cardTitle)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text([anime.type?.title, anime.status?.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let rating = anime.rateAvg {
                Label(rating, systemImage: "star.fill")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .help(anime.displayTitle)
        .accessibilityElement(children: .combine)
    }
}

struct HomeView: View {
    @StateObject private var vm = HomeViewModel()
    @ObservedObject private var personalStore = LibraryCollectionsStore.shared
    @ObservedObject private var favorites = FavoritesStore.current
    @ObservedObject private var favMeta = FavMetaStore.shared
    @ObservedObject private var history = HistoryStore.current
    @ObservedObject private var progress = ProgressStore.shared
    @ObservedObject private var router = AppRouter.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let site = LibSite.current

    @AppStorage("discovery.mode.v3") private var discoveryMode: DiscoveryMode = .balanced
    @State private var confirmClear = false
    @State private var showAllHistory = false
    @State private var readRefresh = 0
    @State private var continueAnime: Anime?
    @State private var pushContinue = false

    private func favStatus(_ a: Anime) -> ListStatus? {
        favorites.contains(a) ? favMeta.status(a) : nil
    }

    private var recommendedPopular: [Anime] {
        vm.popular.filter { !personalStore.personal($0.id, site: site).hiddenFromRecommendations }
    }
    private var recommendedTop: [Anime] {
        vm.top.filter { !personalStore.personal($0.id, site: site).hiddenFromRecommendations }
    }
    private var todayPick: Anime? {
        var seen = Set<Int>()
        let pool = (recommendedTop.prefix(12) + recommendedPopular.prefix(10)).filter { seen.insert($0.id).inserted }
        guard !pool.isEmpty else { return nil }
        let day = Calendar.current.ordinality(of: .day, in: .year, for: Date()) ?? 1
        return pool[day % pool.count]
    }

    private func discoveryTraits(_ anime: Anime) -> DiscoveryTraits {
        DiscoveryTraits(genres: anime.genres?.map(\.title) ?? [],
                        tags: anime.tags?.map(\.title) ?? [], authors: anime.authors?.map(\.title) ?? [])
    }

    private func discoveryProjection(_ pool: [Anime]) -> (matches: [DiscoveryMatch], titles: [Int: Anime], known: [Int: Anime], hidden: Set<Int>) {
        let historyIDs = Set(history.items.map { $0.anime.id })
        let favoriteIDs = Set(favorites.items.map(\.id))
        let collected = personalStore.collections(site: site).reduce(into: Set<Int>()) { $0.formUnion($1.members) }
        let hidden = Set(personalStore.snapshot.personal.compactMap { key, value -> Int? in
            guard key.hasPrefix(site.key + ":"), value.hiddenFromRecommendations else { return nil }
            return Int(key.dropFirst(site.key.count + 1))
        })
        let known = Dictionary((favorites.items + history.items.map(\.anime)).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let seeds = known.values.sorted { $0.id < $1.id }.map { anime -> DiscoverySeed in
            let p = personalStore.personal(anime.id, site: site)
            return DiscoverySeed(traits: discoveryTraits(anime), status: favMeta.status(anime, site: site)?.rawValue,
                                 rating: p.rating, heardOf: historyIDs.contains(anime.id), favorite: favoriteIDs.contains(anime.id),
                                 rereading: p.rereading, collected: collected.contains(anime.id), hidden: p.hiddenFromRecommendations)
        }
        let excluded = favoriteIDs.union(historyIDs).union(collected).union(hidden)
            .union(pool.filter { favMeta.status($0, site: site) != nil }.map(\.id))
        let ranked = DiscoveryPolicy.rank(pool.map { DiscoveryCandidate(id: $0.id, traits: discoveryTraits($0)) },
                                          seeds: seeds, excluded: excluded)
        let matches = DiscoveryPolicy.arrange(ranked, mode: discoveryMode, limit: 6)
        let titles = Dictionary(pool.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return (matches, titles, known, hidden)
    }

    private var discoveryPicker: some View {
        Picker("Подборка", selection: $discoveryMode) {
            Text("Баланс").tag(DiscoveryMode.balanced)
            Text("По вкусу").tag(DiscoveryMode.familiar)
            Text("Исследовать").tag(DiscoveryMode.explore)
        }.pickerStyle(.segmented).frame(maxWidth: 320)
    }

    private func discoveryCard(_ match: DiscoveryMatch, anime: Anime) -> some View {
        let reason = match.reasons.isEmpty ? "Знакомство с каталогом" : match.reasons.joined(separator: " · ")
        return HStack(alignment: .center, spacing: 10) {
            TitleLink(anime: anime) {
                HStack(alignment: .center, spacing: 10) {
                    RemoteImage(url: anime.posterURL ?? anime.imageURL, maxPixel: 300, referer: site.referer)
                        .frame(width: 48, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(anime.cardTitle).font(.subheadline.weight(.semibold))
                            .lineLimit(2).multilineTextAlignment(.leading)
                        Text(reason).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(2).multilineTextAlignment(.leading)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .combine)
            }
            .buttonStyle(.plain)
            .help(anime.displayTitle + " · " + reason)
            Button {
                personalStore.setRecommendationHidden(anime.id, site: site, hidden: true)
            } label: {
                Image(systemName: "eye.slash").frame(width: 32, height: 36)
            }
            .buttonStyle(.borderless)
            .help("Не интересно")
            .accessibilityLabel("Не интересно: " + anime.displayTitle)
        }.padding(10)
            .frame(maxWidth: .infinity, minHeight: 94, alignment: .leading)
            .macContentPanel()
    }

    @ViewBuilder private func discoveryShelf(_ layout: DesktopHomeLayout) -> some View {
        let pool = vm.popular + vm.top + vm.fresh + vm.newest
        if !site.isHentai && !pool.isEmpty {
            let projection = discoveryProjection(pool)
            let hidden = projection.hidden
            let titles = projection.titles
            let known = projection.known
            let matches = projection.matches
            let wide = layout.discoveryColumns > 1
            let headerLayout = wide ? AnyLayout(HStackLayout(spacing: 10))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            VStack(alignment: .leading, spacing: MacDesign.cardGap) {
                headerLayout {
                    Text("Для вас").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    if wide { Spacer(minLength: 0) }
                    discoveryPicker
                    if !hidden.isEmpty {
                        Menu("Скрытые · \(hidden.count)") {
                            ForEach(hidden.sorted(), id: \.self) { id in
                                Button("Вернуть: " + ((titles[id] ?? known[id])?.displayTitle ?? "Тайтл №\(id)")) {
                                    personalStore.setRecommendationHidden(id, site: site, hidden: false)
                                }
                            }
                        }.help("Вернуть скрытые рекомендации")
                    }
                }
                if matches.isEmpty {
                    Text("Нет новых подходящих тайтлов в загруженном каталоге.")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: MacDesign.cardGap, alignment: .top),
                                            count: layout.discoveryColumns), spacing: MacDesign.cardGap) {
                        ForEach(matches) { match in
                            if let anime = titles[match.id] { discoveryCard(match, anime: anime) }
                        }
                    }
                }
            }
        }
    }

    private var hasFeeds: Bool {
        !vm.fresh.isEmpty || !vm.newest.isEmpty || !vm.popular.isEmpty || !vm.top.isEmpty
    }

    private func refresh() async {
        await RequestGate.$refreshMetadata.withValue(true) { await vm.load(force: true) }
    }

    private func openContinue(_ a: Anime) {
        Haptics.tap()
        continueAnime = a
        pushContinue = true
    }

    private func removeHistory(_ item: HistoryItem) {
        Haptics.tap()
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.20)) { history.remove(item.anime.id) }
    }

    private func resumeSnapshot(_ item: HistoryItem) -> HomeResumeSnapshot {
        // ReadPosStore deliberately doesn't publish on every page scroll.
        // Recompute the snapshot on the main window's return to key status.
        _ = readRefresh
        if site.isBook, let r = ReadPosStore.shared.get(item.anime.readKey(site: site)), r.c == item.episodeID {
            if let total = r.n, let page = DesktopHomeLayout.displayPage(index: r.p, count: total) {
                return HomeResumeSnapshot(fraction: DesktopHomeLayout.resumeFraction(completed: Double(page), total: Double(total)),
                                          text: "Стр. \(page) из \(total)")
            }
            if r.pct > 0 {
                let fraction = DesktopHomeLayout.resumeFraction(completed: Double(r.pct), total: 100)
                return HomeResumeSnapshot(fraction: fraction, text: "\(min(100, r.pct))% прочитано")
            }
        } else if !site.isBook, let p = progress.get(item.episodeID), p.position > 1 {
            let fraction = DesktopHomeLayout.resumeFraction(completed: p.position, total: p.duration)
            if let fraction, fraction >= 0.92, p.finished {
                return HomeResumeSnapshot(fraction: fraction, text: "Серия просмотрена")
            }
            let label = fraction == nil ? formatTime(p.position) : "\(formatTime(p.position)) из \(formatTime(p.duration))"
            return HomeResumeSnapshot(fraction: fraction, text: label)
        }
        return HomeResumeSnapshot(fraction: nil, text: "")
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(site.title)
                .font(.largeTitle.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if !history.items.isEmpty {
                Menu {
                    Button(role: .destructive) { confirmClear = true } label: {
                        Label("Очистить историю", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .frame(width: 28, height: 28)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .help("Управление историей")
                .accessibilityLabel("Управление историей")
            }
            Button { Task { await refresh() } } label: {
                HStack(spacing: 7) {
                    if vm.isLoading { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.clockwise") }
                    Text(vm.isLoading ? "Обновление…" : "Обновить")
                }
                .font(.subheadline.weight(.medium))
            }
            .buttonStyle(.bordered)
            .disabled(vm.isLoading)
            .help("Обновить главную")
        }
    }

    @ViewBuilder private var lastResume: some View {
        if let item = history.items.first {
            Button { openContinue(item.anime) } label: {
                HomeResumeFeature(item: item, site: site, snapshot: resumeSnapshot(item))
            }
            .buttonStyle(.pressable)
            .contextMenu {
                Button(role: .destructive) { removeHistory(item) } label: {
                    Label("Убрать из истории", systemImage: "trash")
                }
            }
        }
    }

    @ViewBuilder private var daily: some View {
        if let pick = todayPick {
            TitleLink(anime: pick) { HomeDailyFeature(anime: pick, site: site) }
                .buttonStyle(.plain)
        }
    }

    @ViewBuilder private func featured(_ layout: DesktopHomeLayout) -> some View {
        if !history.items.isEmpty && todayPick != nil {
            if layout.splitFeatured {
                let available = CGFloat(layout.contentWidth - 16)
                HStack(spacing: 16) {
                    lastResume.frame(width: available * 0.55)
                    daily.frame(width: available * 0.45)
                }
            } else {
                VStack(spacing: 12) { lastResume; daily }
            }
        } else if !history.items.isEmpty {
            lastResume.frame(maxWidth: 640, alignment: .leading)
        } else if todayPick != nil {
            daily.frame(maxWidth: 640, alignment: .leading)
        }
    }

    @ViewBuilder private func historySection(_ layout: DesktopHomeLayout) -> some View {
        if history.items.count > 1 {
            let other = Array(history.items.dropFirst())
            let extra = max(0, other.count - layout.historyColumns)
            let displayed = showAllHistory ? other : Array(other.prefix(layout.historyColumns))
            VStack(alignment: .leading, spacing: 12) {
                if extra > 0 {
                    SectionHeader(title: "Ещё в процессе", action: {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.20)) { showAllHistory.toggle() }
                    }, actionTitle: showAllHistory ? "Свернуть" : "Показать все (\(other.count))", inset: 0)
                } else {
                    SectionHeader(title: "Ещё в процессе", inset: 0)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 12, alignment: .top),
                                         count: layout.historyColumns), spacing: 12) {
                    ForEach(displayed) { item in
                        HomeHistoryTile(item: item, site: site, snapshot: resumeSnapshot(item),
                                        open: { openContinue(item.anime) }, remove: { removeHistory(item) })
                    }
                }
            }
        }
    }

    private func posterSection(_ title: String, items: [Anime], sort: CatalogFilter.SortOption,
                               layout: DesktopHomeLayout, freshFeed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: title, action: { router.openCatalog(sort: sort) }, actionTitle: "Все", inset: 0)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0),
                                                        spacing: CGFloat(DesktopHomeLayout.posterGap), alignment: .top),
                                     count: layout.posterColumns), spacing: 12) {
                ForEach(Array(items.prefix(layout.posterColumns))) { anime in
                    TitleLink(anime: anime) {
                        HomePosterTile(anime: anime, site: site, freshFeed: freshFeed, status: favStatus(anime))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func rankedSection(_ title: String, items: [Anime], sort: CatalogFilter.SortOption) -> some View {
        let list = Array(items.prefix(5))
        return VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: title, action: { router.openCatalog(sort: sort) }, actionTitle: "Все", inset: 0)
            VStack(spacing: 0) {
                ForEach(Array(list.enumerated()), id: \.element.id) { index, anime in
                    TitleLink(anime: anime) {
                        HomeRankRow(anime: anime, site: site, rank: index + 1, status: favStatus(anime))
                    }
                    .buttonStyle(.plain)
                    if index < list.count - 1 { Divider().padding(.leading, 50).padding(.trailing, 12) }
                }
            }
            .padding(.vertical, 4)
            .modifier(HomeSurface())
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func rankings(_ layout: DesktopHomeLayout) -> some View {
        let popular = recommendedPopular
        let top = recommendedTop
        if !popular.isEmpty || !top.isEmpty {
            let split = layout.splitRankings && !popular.isEmpty && !top.isEmpty
            let columns = split ? AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 24))
            columns {
                if !popular.isEmpty {
                    rankedSection(site.isBook ? "Сейчас читают" : "Сейчас смотрят", items: popular, sort: .views)
                }
                if !top.isEmpty {
                    rankedSection("Лучшее по рейтингу", items: top, sort: .rating)
                }
            }
        }
    }

    private var loadingNotice: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.secondary)
            Text(vm.error ?? "").font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Повторить") { Task { await refresh() } }
                .buttonStyle(.bordered)
                .disabled(vm.isLoading)
        }
        .padding(12)
        .modifier(HomeSurface())
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let layout = DesktopHomeLayout(viewport: Double(geo.size.width))
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        header
                        EcosystemHomeBanner(visibleSite: site.key)
                        if !history.items.isEmpty || todayPick != nil { featured(layout) }
                        discoveryShelf(layout)
                        historySection(layout)
                        if vm.error != nil { loadingNotice }
                        if !vm.fresh.isEmpty {
                            posterSection(site.isBook ? "Свежие главы" : "Свежие серии",
                                          items: vm.fresh, sort: .lastEpisode, layout: layout, freshFeed: true)
                        }
                        rankings(layout)
                        if !vm.newest.isEmpty {
                            posterSection("Новинки", items: vm.newest, sort: .newest, layout: layout, freshFeed: false)
                        }
                        if (vm.isLoading || !vm.hasLoaded) && !hasFeeds {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small)
                                Text("Загрузка главной…").font(.subheadline).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                        } else if vm.hasLoaded && !hasFeeds && vm.error == nil && !vm.isLoading {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Нет доступных рекомендаций").font(.headline)
                                Button("Открыть каталог") { router.openCatalog(sort: .views) }
                                    .buttonStyle(.bordered)
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .modifier(HomeSurface())
                        }
                    }
                    .padding(.horizontal, CGFloat(layout.inset))
                    .padding(.top, 18)
                    .padding(.bottom, 32)
                    .frame(width: CGFloat(layout.pageWidth), alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .top)
                }
                .scrollDismissesKeyboard(.immediately)
                .refreshable { await refresh() }
            }
            .background(AppBackground())
            .confirmationDialog("Очистить историю?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Очистить всё", role: .destructive) {
                    withAnimation(reduceMotion ? nil : .default) { history.clear() }
                    showAllHistory = false
                }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Тайтлы будут удалены из списка продолжения. Избранное не изменится.")
            }
            .navigationDestination(for: Anime.self) { DetailView(anime: $0).macPushed() }
            .navigationDestination(for: Novel.self) { NovelDetailView(novel: $0).macPushed(980) }
            .navigationDestination(isPresented: $pushContinue) {
                if let a = continueAnime {
                    if site.isBook { NovelDetailView(novel: Novel(a), autoContinue: true) }
                    else { DetailView(anime: a, autoContinue: true) }
                }
            }
            .task { await vm.load() }
            .onReceive(EcosystemSync.shared.$resumeRequest.compactMap { $0 }) { record in
                guard router.tab == 0, record.key.site.rawValue == site.key,
                      (try? ContinuityBridge.scope()) != nil,
                      let item = history.items.first(where: { $0.anime.id == record.key.titleID && $0.episodeID == record.partID }) else { return }
                guard EcosystemSync.shared.claimResume(record) else { return }
                openContinue(item.anime)
                EcosystemSync.shared.acknowledgeResume(record)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                readRefresh &+= 1
            }
        }
    }
}

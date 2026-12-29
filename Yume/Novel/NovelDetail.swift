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

// MARK: - Ранобэ: экран тайтла
@MainActor
final class NovelDetailViewModel: ObservableObject {
    @Published var anime: Anime
    @Published var chapters: [NovelChapter] = []
    @Published var isLoading = true
    @Published var error: String?
    @Published var offline = false

    private let networkSite = LibSite.current
    init(anime: Anime) { self.anime = anime }

    func load() async {
        isLoading = true
        error = nil
        guard let slug = anime.slugUrl else {
            error = "У тайтла нет адреса"
            isLoading = false
            return
        }
        async let d = AnimelibAPI.shared.details(slug: slug)
        async let c = NovelService.chapters(slug: slug)
        if let full = try? await d, LibSite.current == networkSite { anime = full }
        guard !Task.isCancelled, LibSite.current == networkSite else { isLoading = false; return }
        do {
            let list = try await c
            guard !Task.isCancelled, LibSite.current == networkSite else { isLoading = false; return }
            chapters = list
            offline = false
            let store = networkSite.isManga ? OfflineStore.manga : OfflineStore.shared
            store.refresh(novel: anime, chapters: list, site: networkSite)
        } catch {
            guard !Task.isCancelled, LibSite.current == networkSite else { isLoading = false; return }
            let store = networkSite.isManga ? OfflineStore.manga : OfflineStore.shared
            let saved = store.accepts(anime, site: networkSite) ? store.savedChapters(anime.id) : []
            if saved.isEmpty {
                self.error = error.localizedDescription
            } else {
                chapters = saved
                offline = true
            }
        }
        isLoading = false
    }

    var volumeGroups: [(volume: String, indices: [Int])] {
        var order: [String] = []
        var map: [String: [Int]] = [:]
        for (i, c) in chapters.enumerated() {
            if map[c.volume] == nil { order.append(c.volume) }
            map[c.volume, default: []].append(i)
        }
        return order.map { ($0, map[$0] ?? []) }
    }
}

struct ReaderStart: Identifiable {
    let id: Int
}

/// Плашка загрузки: закреплена внизу экрана, поэтому не двигает список глав при появлении и исчезновении.
struct DownloadBannerView: View {
    @ObservedObject var dl: DownloadManager
    @ObservedObject var progress: DownloadProgress

    var body: some View {
        HStack(spacing: 10) {
            if !dl.paused && dl.current?.site == LibSite.current.key { ProgressView() }
            Text("В очереди: \(dl.total)" + (dl.visibleStatus.isEmpty ? "" : " · " + dl.visibleStatus))
                .font(.caption)
                .lineLimit(1)
            Spacer()
            if dl.failedCount > 0 { Button("Повторить") { dl.retryFailed() } }
            Button(dl.paused ? "Продолжить все" : "Пауза всех") {
                if dl.paused { dl.resumeAll() } else { dl.pauseAll() }
            }.disabled(dl.queueBlocked)
            Button("Отменить очередь") { dl.cancelAll() }.disabled(dl.queueBlocked)
                .font(.caption.bold())
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.1), lineWidth: 0.5))
        .padding(.horizontal, 16).padding(.bottom, 8)
    }
}

struct NovelDetailView: View {
    @StateObject private var vm: NovelDetailViewModel
    @ObservedObject private var read = ReadStore.shared
    @ObservedObject private var favorites = FavoritesStore.current
    @ObservedObject private var quick = QuickAccessStore.shared
    @State private var expanded = false
    @State private var reversed = false
    @State private var reader: ReaderStart?
    @State private var showComments = false
    @State private var showBookmark = false
    @State private var showPersonal = false
    private let librarySite = LibSite.current
    @ObservedObject private var store = OfflineStore.current
    @ObservedObject private var dl = DownloadManager.shared
    @State private var confirmRemove = false
    @State private var showEstimate = false
    @State private var estimateMsg = ""
    @State private var estimateIdx: [Int] = []
    private var isManga: Bool { LibSite.current.isManga }
    private let autoContinue: Bool
    @State private var didAutoContinue = false

    init(novel: Novel, autoContinue: Bool = false) {
        _vm = StateObject(wrappedValue: NovelDetailViewModel(anime: novel.anime))
        self.autoContinue = autoContinue
    }

    private var resumePctText: String {
        if let rp = ReadPosStore.shared.get(vm.anime.readKey), rp.pct > 0,
           vm.chapters.indices.contains(resumeIndex), vm.chapters[resumeIndex].id == rp.c {
            return " · \(rp.pct)%"
        }
        return ""
    }

    private var resumeIndex: Int {
        if let last = read.lastChapter(vm.anime.readKey),
           let i = vm.chapters.firstIndex(where: { $0.id == last }) { return i }
        return 0
    }

    private func doQueue(_ idx: [Int]) {
        dl.enqueue(novel: vm.anime, all: vm.chapters, targets: idx.map { vm.chapters[$0] }, site: librarySite)
    }

    private func queue(_ idx: [Int]) {
        let todo = idx.filter { vm.chapters.indices.contains($0)
            && !store.isDownloaded(vm.anime, vm.chapters[$0].id, site: librarySite)
            && !dl.isPending(novel: vm.anime, chapter: vm.chapters[$0].id, site: librarySite) }
        guard !todo.isEmpty else { return }
        let avg = store.avgChapterBytes ?? (isManga ? 20_000_000 : 800_000)
        let est = avg * todo.count
        let used = OfflineStore.usedBytes
        let limit = OfflineStore.limitBytes
        let over = limit > 0 && used + est > limit
        if over || todo.count >= 10 {
            var m = "Примерно \(fmtBytes(est))"
            m += store.avgChapterBytes == nil ? " (грубая оценка, пока нет скачанных глав). " : " (по среднему размеру ваших глав). "
            m += "Сейчас занято \(fmtBytes(used))" + (limit > 0 ? " из \(fmtBytes(limit))." : ".")
            if over { m += " Лимит будет превышен, очередь будет сохранена и поставлена на паузу." }
            estimateMsg = m
            estimateIdx = todo
            showEstimate = true
        } else {
            doQueue(todo)
        }
    }

    private func nextIndices(_ n: Int) -> [Int] {
        let start = read.lastChapter(vm.anime.readKey) == nil ? 0 : resumeIndex
        let ids = vm.chapters.map(\.id)
        let saved = Set(ids.filter { store.isDownloaded(vm.anime, $0, site: librarySite) })
        let queued = Set(ids.filter { dl.isPending(novel: vm.anime, chapter: $0, site: librarySite) })
        // Opened does not mean completed; keep the current/partial chapter in coverage.
        let reserve = OfflineWorkPolicy.trip(ids: ids, start: start, count: n, completed: [], saved: saved, queued: queued)
        let targets = Set(reserve.targets)
        return vm.chapters.indices.filter { targets.contains(vm.chapters[$0].id) }
    }

    private var downloadMenu: some View {
        Menu {
            Button { queue(Array(vm.chapters.indices)) } label: {
                Label("Скачать все главы", systemImage: "arrow.down.circle")
            }
            Button {
                queue(vm.chapters.indices.filter { !read.isRead(vm.anime.readKey, vm.chapters[$0].id) })
            } label: {
                Label("Скачать ещё не открывавшиеся", systemImage: "book.closed")
            }
            Menu {
                ForEach([5, 10, 25, 50], id: \.self) { n in
                    Button("\(n) глав") { queue(nextIndices(n)) }
                }
            } label: {
                Label("В дорогу · запас глав…", systemImage: "suitcase.rolling")
            }
            if (store.accepts(vm.anime, site: librarySite) ? store.downloadedCount(vm.anime.id) : 0) > 0 {
                Divider()
                Button(role: .destructive) { confirmRemove = true } label: {
                    Label("Удалить загруженные", systemImage: "trash")
                }
            }
        } label: {
            let n = (store.accepts(vm.anime, site: librarySite) ? store.downloadedCount(vm.anime.id) : 0)
            Label(n > 0 ? "Скачано: \(n)" : "Скачать", systemImage: "arrow.down.circle")
                .font(.footnote)
        }
    }

    @ViewBuilder
    private func volumeButton(_ idx: [Int]) -> some View {
        let all = idx.allSatisfy { store.isDownloaded(vm.anime, vm.chapters[$0].id, site: librarySite) }
        if all {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green).font(.footnote)
        } else {
            Button { queue(idx) } label: {
                Label("Скачать том", systemImage: "arrow.down.circle").font(.caption)
            }
            .buttonStyle(.pressable)
            .foregroundStyle(Theme.accent)
        }
    }

    private var novelPills: [(String, String)] {
        var p: [(String, String)] = []
        if let r = vm.anime.rateAvg { p.append(("star.fill", r)) }
        if let s = vm.anime.status?.title, !s.isEmpty { p.append(("dot.radiowaves.left.and.right", s)) }
        if let t = vm.anime.type?.title, !t.isEmpty { p.append(("book", t)) }
        if let a = vm.anime.ageRestriction?.title, !a.isEmpty { p.append(("exclamationmark.shield", a)) }
        if !vm.chapters.isEmpty { p.append(("list.bullet", "\(vm.chapters.count) гл.")) }
        if let last = vm.chapters.compactMap({ $0.date }).max() { p.append(("clock", ChapterAge.ago(last))) }
        return p
    }

    private func row(_ i: Int) -> some View {
        let c = vm.chapters[i]
        let isRead = read.isRead(vm.anime.readKey, c.id)
        let saved = store.isDownloaded(vm.anime, c.id, site: librarySite)
        return HStack(spacing: 8) {
            Button { reader = ReaderStart(id: i) } label: {
                HStack(spacing: 12) {
                    Text(c.number)
                        .font(.footnote.bold())
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(isRead ? Color.secondary : Color.primary)
                        .frame(width: 38, height: 38)
                        .background(isRead ? Color.gray.opacity(0.22) : Theme.accent.opacity(0.28), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.name.isEmpty ? "Глава \(c.number)" : c.name)
                            .font(.subheadline)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        if let f = dl.failure(novel: vm.anime, chapter: c.id, site: librarySite) {
                            Text(f).font(.caption2).foregroundStyle(Color.orange).lineLimit(1)
                        } else if let dt = c.date {
                            Text((isRead ? "Прочитано · " : "") + ChapterAge.ago(dt) + " · " + ChapterAge.full(dt))
                                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        } else if isRead {
                            Text("Прочитано").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(isRead ? Color.secondary : Color.primary)
                    Spacer()
                    Image(systemName: isRead ? "checkmark.circle.fill" : "book.fill")
                        .foregroundStyle(isRead ? Color.gray : Theme.accent)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            ChapterDownloadButton(novel: vm.anime, chapters: vm.chapters, chapter: c)
        }
        .padding(10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1).allowsHitTesting(false) }
        .contextMenu {
            if saved {
                Button(role: .destructive) { store.remove(novel: vm.anime.id, chapter: c.id) } label: {
                    Label("Удалить загрузку", systemImage: "trash")
                }
            } else {
                Button { queue([i]) } label: { Label("Скачать главу", systemImage: "arrow.down.circle") }
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                TitleHero(cover: vm.anime.largeImageURL ?? vm.anime.imageURL, title: vm.anime.displayTitle,
                          subtitle: (vm.anime.name != nil && vm.anime.name != vm.anime.displayTitle) ? vm.anime.name : nil,
                          pills: novelPills,
                          action: vm.chapters.isEmpty ? nil : AnyView(
                            PrimaryActionButton(icon: "book.fill",
                                                title: read.lastChapter(vm.anime.readKey) == nil
                                                    ? "Начать читать"
                                                    : "Продолжить: Глава \(vm.chapters[resumeIndex].number)" + resumePctText) {
                                reader = ReaderStart(id: resumeIndex)
                            }))

                TitleOverview(summary: vm.anime.summary, genres: vm.anime.genres ?? [],
                              tags: vm.anime.tags ?? [], expanded: $expanded)

                TitleActionsRow(anime: vm.anime) { showComments = true }

                HStack {
                    Text("Главы").font(.title2.bold())
                    if !vm.chapters.isEmpty {
                        Text("\(vm.chapters.count)").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !vm.chapters.isEmpty { downloadMenu }
                    if vm.chapters.count > 1 {
                        Button { withAnimation { reversed.toggle() } } label: {
                            Label(reversed ? "Сначала новые" : "Сначала старые", systemImage: "arrow.up.arrow.down")
                                .font(.footnote)
                        }
                        .padding(.leading, 6)
                    }
                }
                if let n = dl.notice {
                    Text(n).font(.footnote).foregroundStyle(Color.orange)
                }
                if vm.offline {
                    Text("Нет сети: показаны только скачанные главы.")
                        .font(.footnote).foregroundStyle(Color.orange)
                }
                if vm.isLoading { ProgressView().controlSize(.small) }
                if let e = vm.error {
                    HStack {
                        Text(e).foregroundStyle(.secondary).font(.footnote)
                        Button("Повторить") { Task { await vm.load() } }
                            .buttonStyle(.bordered)
                    }
                }
                if !vm.isLoading && vm.chapters.isEmpty && vm.error == nil {
                    Text("Глав пока нет").foregroundStyle(.secondary)
                }
                LazyVStack(alignment: .leading, spacing: 8) {
                    let groups = reversed ? Array(vm.volumeGroups.reversed()) : vm.volumeGroups
                    ForEach(Array(groups.enumerated()), id: \.offset) { _, g in
                        HStack {
                            Text("Том \(g.volume)")
                                .font(.footnote.weight(.bold))
                                .padding(.horizontal, 12).padding(.vertical, 5)
                                .glassCapsule()
                            Spacer()
                            volumeButton(g.indices)
                        }
                        .padding(.top, 12)
                        AdaptiveList(minWidth: 400) {
                            ForEach(reversed ? Array(g.indices.reversed()) : g.indices, id: \.self) { i in
                                row(i)
                            }
                        }
                    }
                }
            }
            .titleDetailColumn()
        }
        .background(AppBackground())
        .safeAreaInset(edge: .bottom) {
            if dl.total > 0 { DownloadBannerView(dl: dl, progress: dl.progress) }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navBar)
        .navigationDestination(for: AuthorRef.self) { AuthorView(author: $0).macPushed() }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let u = titleURL(vm.anime) {
                    Link(destination: u) { Image(systemName: "safari") }
                    ShareLink(item: u) { Image(systemName: "square.and.arrow.up") }
                }
                Button { quick.toggle(vm.anime) } label: { Image(systemName: quick.contains(vm.anime) ? "pin.fill" : "pin") }
                    .help(quick.contains(vm.anime) ? "Убрать из быстрого доступа" : "В быстрый доступ")
                Button { showBookmark = true } label: { Image(systemName: "bookmark") }
                    .help("Закладки")
                Button { showPersonal = true } label: { Image(systemName: "tag") }
                    .help("Личные данные и коллекции")
                    .accessibilityLabel("Личные данные и коллекции")
                Button { favorites.toggle(vm.anime) } label: {
                    Image(systemName: favorites.contains(vm.anime) ? "heart.fill" : "heart")
                        .foregroundStyle(favorites.contains(vm.anime) ? Color.pink : Color.primary)
                }
            }
        }
        .task {
            await vm.load()
            if autoContinue, !didAutoContinue, !vm.chapters.isEmpty {
                didAutoContinue = true
                reader = ReaderStart(id: resumeIndex)
            }
        }
        .macSheet(isPresented: $showComments, showsClose: false) { CommentsView(anime: vm.anime) }
        .macSheet(isPresented: $showBookmark, title: "В список") { BookmarkSheet(anime: vm.anime) }
        .macSheet(isPresented: $showPersonal, showsClose: false) {
            LibraryTitleEditor(anime: vm.anime, site: librarySite)
        }
        .confirmationDialog("Скачать \(estimateIdx.count) гл.?", isPresented: $showEstimate, titleVisibility: .visible) {
            Button("Скачать") { doQueue(estimateIdx) }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text(estimateMsg)
        }
        .confirmationDialog("Удалить загруженные главы этого тайтла?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) {
                guard !dl.isWriting(novel: vm.anime.id, store: store) else { return }
                store.remove(novel: vm.anime.id)
                if vm.offline && store.downloadedCount(vm.anime.id) == 0 { vm.chapters = [] }
            }
        }
        .hostWindow(item: $reader, frameName: "reader") { r in
            if isManga {
                MangaReaderView(novel: vm.anime, chapters: vm.chapters, start: r.id)
            } else {
                NovelReaderView(novel: vm.anime, chapters: vm.chapters, start: r.id)
            }
        }
    }
}

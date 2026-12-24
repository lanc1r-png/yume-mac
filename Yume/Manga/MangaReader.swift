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

struct MangaReaderView: View {
    let novel: Anime
    let chapters: [NovelChapter]
    private let networkSite: LibSite
    @State private var index: Int
    @State private var pages: [MangaPage] = []
    @State private var loading = true
    @State private var error: String?
    @State private var chromeHidden = false
    @AppStorage("manga.mac.fill") private var fillWidth = false
    @AppStorage("manga.mac.counter") private var showCounter = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var viewport = CGSize(width: 1200, height: 800)
    @State private var loadGeneration = UUID()
    @State private var loadedChapterID: Int?
    @State private var direction = 1
    @State private var autoAdvanceTask: Task<Void, Never>?
    @State private var current = 0
    @State private var scrollPage = 0
    @State private var showChapters = false
    @State private var pendingPage: Int?
    @State private var jumpTick = 0
    @State private var showComments = false
    /// Комментарии загружаются только по кнопке нижней панели.
    @State private var commentsCache = ChapterCommentsCache()
    @State private var preloadTask: Task<Void, Never>?
    @State private var titleMode: String
    @State private var prefs: MangaTitlePrefs
    @State private var showSettings = false
    @State private var visionMode: DesktopVisionMode?
    @State private var visionPage = 0
    @State private var exportRequest: UUID?
    @State private var exportTask: Task<Void, Never>?
    @State private var exportDocument: DesktopPageFileDocument?
    @State private var exportType: UTType = .image
    @State private var exportFilename = "page"
    @State private var showSavePage = false
    @State private var exportError: String?
    private var exportBusy: Bool { exportRequest != nil || showSavePage }
    @State private var sliding = false
    @State private var sliderValue = 0.0
    @State private var scroller = AutoScroller()
    @State private var autoOn = false
    @State private var autoNote = ""
    @AppStorage("manga.auto.speed") private var autoSpeed = 60.0
    @AppStorage("manga.auto.next") private var autoNext = true
    @AppStorage("manga.mode.default") private var defaultMode = "auto"
    @AppStorage("manga.anim") private var anim = "slide"
    @AppStorage("manga.autobg") private var gAutoBG = false
    @AppStorage("manga.f.dim") private var gDim = 0.0
    @AppStorage("manga.f.warm") private var gWarm = 0.0
    @AppStorage("manga.f.gray") private var gGray = false
    @Environment(\.hostDismiss) private var dismiss

    init(novel: Anime, chapters: [NovelChapter], start: Int) {
        self.novel = novel
        self.chapters = chapters
        let site = LibSite.current
        self.networkSite = site
        let suffix = "\(site.key).\(novel.id)"
        let defaults = UserDefaults.standard
        _titleMode = State(initialValue: defaults.string(forKey: "manga.mode.\(suffix)") ?? "auto")
        let saved = defaults.data(forKey: "manga.tprefs.\(suffix)")
            .flatMap { try? JSONDecoder().decode(MangaTitlePrefs.self, from: $0) }
        _prefs = State(initialValue: saved ?? MangaTitlePrefs())
        _index = State(initialValue: min(max(start, 0), max(chapters.count - 1, 0)))
    }

    private var own: Bool { prefs.enabled }
    private var effAnim: String { own ? prefs.anim : anim }
    private var effAutoBG: Bool { own ? prefs.autoBG : gAutoBG }
    private var effAutoNext: Bool { own ? prefs.autoNext : autoNext }
    private var effSpeed: Double { own ? prefs.speed : autoSpeed }
    private var effDim: Double { own ? prefs.dim : gDim }
    private var effWarm: Double { own ? prefs.warm : gWarm }
    private var effGray: Bool { own ? prefs.gray : gGray }

    /// Значение читается и пишется либо в свои настройки тайтла, либо в общие.
    private func bind<T>(_ path: WritableKeyPath<MangaTitlePrefs, T>, _ global: Binding<T>) -> Binding<T> {
        Binding(get: { own ? prefs[keyPath: path] : global.wrappedValue },
                set: { v in if own { prefs[keyPath: path] = v } else { global.wrappedValue = v } })
    }

    private var ownBinding: Binding<Bool> {
        Binding(get: { prefs.enabled },
                set: { on in
                    if on && !prefs.enabled {
                        prefs.anim = anim; prefs.autoBG = gAutoBG; prefs.autoNext = autoNext
                        prefs.speed = autoSpeed; prefs.dim = gDim; prefs.warm = gWarm; prefs.gray = gGray
                    }
                    prefs.enabled = on
                })
    }

    private var chapter: NovelChapter? { chapters.indices.contains(index) ? chapters[index] : nil }

    /// Манхву, маньхуа и длинные полосы читаем лентой, обычную мангу листаем.
    private var autoVertical: Bool {
        let t = (novel.type?.title ?? "").lowercased()
        if t.contains("манхв") || t.contains("маньхуа") || t.contains("веб") { return true }
        let r = pages.map { $0.ratio }.filter { $0 > 0 }.sorted()
        if r.isEmpty { return false }
        return r[r.count / 2] > 1.9
    }

    private var shown: Int { vertical ? scrollPage : current }
    private var readKey: Int { novel.readKey(site: networkSite) }
    private var prefsSuffix: String { "\(networkSite.key).\(novel.id)" }
    private var activeChapter: Bool { loadedChapterID == chapter?.id && !loading && !pages.isEmpty }
    private var renderedPages: [MangaPage] {
        pages.map { $0.rendered(viewport: viewport, scale: displayScale, fit: !vertical && !fillWidth) }
    }
    private var renderSignature: CGFloat {
        guard pages.indices.contains(DesktopReaderPolicy.clamp(shown, count: pages.count)) else { return 0 }
        return render(pages[DesktopReaderPolicy.clamp(shown, count: pages.count)]).pxWidth
    }

    private func render(_ p: MangaPage) -> MangaPage {
        p.rendered(viewport: viewport, scale: displayScale, fit: !vertical && !fillWidth)
    }

    private func persistPos() {
        guard let ch = chapter, activeChapter, visionMode != nil || pendingPage == nil else { return }
        let n = DesktopReaderPolicy.clamp(visionMode != nil ? visionPage : shown, count: pages.count)
        let pct = pages.count > 1 ? n * 100 / (pages.count - 1) : 0
        ReadPosStore.shared.set(readKey, ReadPos(c: ch.id, p: n, b: 0, pct: pct, t: Int(Date().timeIntervalSince1970),
                                               n: pages.count, mangaPageID: pages[n].sourceID))
    }

    private var vertical: Bool {
        switch titleMode == "auto" ? defaultMode : titleMode {
        case "scroll": return true
        case "pages": return false
        default: return autoVertical
        }
    }

    private func go(_ delta: Int) {
        let n = index + delta
        guard chapters.indices.contains(n) else { return }
        selectChapter(n)
    }

    private func selectChapter(_ newIndex: Int) {
        guard visionMode == nil, chapters.indices.contains(newIndex), newIndex != index else { return }
        persistPos()
        cancelPageExport()
        autoAdvanceTask?.cancel()
        preloadTask?.cancel()
        loadGeneration = UUID()
        loadedChapterID = nil
        loading = true
        pendingPage = nil
        pages = []
        current = 0
        scrollPage = 0
        sliderValue = 0
        sliding = false
        Haptics.tap()
        index = newIndex
    }

    private func turn(_ delta: Int) {
        guard activeChapter, !vertical else { return }
        let n = current + delta
        guard (0...pages.count).contains(n) else { return }
        direction = delta > 0 ? 1 : -1
        withAnimation(reduceMotion ? nil : .easeInOut(duration: effAnim == "book" ? 0.32 : 0.22)) { current = n }
    }

    private func pagesReady() -> Bool {
        guard !pages.isEmpty else { return false }
        let lo = min(max(scrollPage, 0), pages.count - 1)
        let hi = min(lo + 1, pages.count - 1)
        for k in lo...hi {
            let p = render(pages[k])
            if ImageCache.shared.object(forKey: p.cacheKey) == nil { return false }
        }
        return true
    }

    private func setAuto(_ on: Bool) {
        autoOn = on
        if on {
            scroller.speed = CGFloat(effSpeed)
            scroller.canAdvance = { activeChapter && pendingPage == nil && !showSettings && !showComments && !showChapters && pagesReady() }
            scroller.onEnd = {
                guard activeChapter else { return false }
                let chapterID = chapter?.id
                autoAdvanceTask?.cancel()
                autoAdvanceTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    guard !Task.isCancelled, autoOn, chapter?.id == chapterID,
                          scroller.isAtBottom, !showComments, !showSettings, !showChapters else {
                        scroller.rearmEnd()
                        return
                    }
                    if effAutoNext && index + 1 < chapters.count {
                        go(1)
                    } else {
                        setAuto(false)
                        chromeHidden = false
                    }
                }
                return true
            }
            scroller.onBlocked = { b in autoNote = b ? "Жду загрузки страниц…" : "" }
            autoNote = ""
            withAnimation(.easeInOut(duration: 0.2)) { chromeHidden = true }
            scroller.start()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                if !Task.isCancelled && autoOn && scroller.scrollView == nil { autoNote = "Не нашёл ленту для прокрутки" }
            }
        } else {
            autoAdvanceTask?.cancel()
            scroller.stop()
            autoNote = ""
        }
    }

    private func handleTap(_ x: CGFloat) {
        if vertical && autoOn {
            setAuto(false)
            withAnimation(.easeInOut(duration: 0.2)) { chromeHidden = false }
            return
        }
        if vertical || !Settings.bool("manga.tapzones", true) {
            withAnimation(.easeInOut(duration: 0.2)) { chromeHidden.toggle() }
            return
        }
        if x < 0.3 { turn(-1) }
        else if x > 0.7 { turn(1) }
        else { withAnimation(.easeInOut(duration: 0.2)) { chromeHidden.toggle() } }
    }

    /// Only a small sliding window of decoded images and speculative disk requests.
    private func preload(from start: Int) {
        preloadTask?.cancel()
        let list = renderedPages
        let plan = DesktopReaderPolicy.prefetch(page: start, count: list.count, expensive: DownloadManager.shared.expensive)
        preloadTask = Task {
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            for id in plan.near {
                guard !Task.isCancelled else { return }
                _ = await MangaImageStore.shared.image(for: list[id])
            }
            for id in plan.disk {
                guard !Task.isCancelled else { return }
                await MangaImageStore.shared.warm(list[id])
            }
        }
    }

    private var fillView: some View {
        ScrollView(.vertical) {
            Group {
                if current < pages.count {
                    MangaPageView(page: render(pages[current]), vertical: true, autoBG: effAutoBG, onTap: handleTap)
                } else {
                    endCard.frame(height: 420)
                }
            }
            .background(ScrollFinder { scroller.scrollView = $0 })
        }
        .ignoresSafeArea()
    }

    private func toggleFullscreenOnly() {
        let on = !MacFullscreen.isOn
        withAnimation(.easeInOut(duration: 0.2)) { chromeHidden = on }
        MacFullscreen.toggle()
    }

    /// Лента (манхва): стрелки, пробел и PageUp/PageDown прокручивают.
    private func scrollStep(_ dir: CGFloat, page: Bool) {
        guard activeChapter else { return }
        guard let sv = scroller.scrollView, let doc = sv.documentView else { return }
        let clip = sv.contentView
        let maxY = max(doc.frame.height - clip.bounds.height, 0)
        let step = page ? clip.bounds.height * 0.88 : 160
        let ny = min(max(clip.bounds.origin.y + dir * step, 0), maxY)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: ny))
        }
        sv.reflectScrolledClipView(clip)
    }

    /// Прокрутка внутри страницы; дошли до края — следующая или предыдущая страница.
    private func fillStep(_ dir: CGFloat, page: Bool) {
        guard activeChapter else { return }
        if current == pages.count { if dir < 0 { turn(-1) }; return }
        guard let sv = scroller.scrollView, let doc = sv.documentView else { turn(dir > 0 ? 1 : -1); return }
        let clip = sv.contentView
        let maxY = max(doc.frame.height - clip.bounds.height, 0)
        let y = clip.bounds.origin.y
        let step = page ? clip.bounds.height * 0.88 : 140
        if dir > 0, y >= maxY - 1 { turn(1); return }
        if dir < 0, y <= 1 { if page { turn(-1) }; return }
        let ny = min(max(y + dir * step, 0), maxY)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: ny))
        }
        sv.reflectScrolledClipView(clip)
    }

    private var pageTransition: AnyTransition {
        guard !reduceMotion else { return .identity }
        switch effAnim {
        case "book":
            return .asymmetric(insertion: .modifier(
                active: DesktopBookLeaf(angle: direction > 0 ? -82 : 82, forward: direction > 0),
                identity: DesktopBookLeaf(angle: 0, forward: direction > 0)),
                removal: .opacity)
        case "fade": return .opacity
        default:
            return .asymmetric(insertion: .move(edge: direction > 0 ? .trailing : .leading).combined(with: .opacity),
                               removal: .move(edge: direction > 0 ? .leading : .trailing).combined(with: .opacity))
        }
    }

    private var pagedView: some View {
        ZStack {
            Group {
                if fillWidth {
                    fillView
                } else if current < pages.count {
                    MangaPageView(page: render(pages[current]), autoBG: effAutoBG, onTap: handleTap, onTurn: turn)
                } else {
                    endCard
                }
            }
            .id(current)
            .transition(pageTransition)
        }
        .clipped()
        .ignoresSafeArea()
    }

    private var stripView: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(pages) { p in
                            MangaPageView(page: render(p), vertical: true, autoBG: effAutoBG, onTap: handleTap)
                                .id(p.id)
                                .background(GeometryReader { frame in
                                    Color.clear.preference(key: DesktopPageFrames.self,
                                        value: [p.id: frame.frame(in: .named("desktop-reader-strip"))])
                                })
                        }
                        endCard.frame(height: 360).id(pages.count)
                    }
                    .background(ScrollFinder { scroller.scrollView = $0 })
                }
                .coordinateSpace(name: "desktop-reader-strip")
                .onPreferenceChange(DesktopPageFrames.self) { frames in
                    guard activeChapter else { return }
                    if let target = pendingPage {
                        guard let frame = frames[target], frame.maxY > 0, frame.minY < geo.size.height else { return }
                        pendingPage = nil
                        scrollPage = target
                        persistPos()
                        return
                    }
                    if let visible = DesktopReaderPolicy.visiblePage(frames: frames, height: geo.size.height),
                       scrollPage != visible {
                        scrollPage = visible
                    }
                }
                .task(id: jumpTick) {
                    guard let target = pendingPage else { return }
                    // Let the lazy stack lay out before restoring/seeking.
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo(target, anchor: .top)
                    // Retry once if the initial layout was not ready; don't save a speculative page.
                    try? await Task.sleep(nanoseconds: 180_000_000)
                    guard !Task.isCancelled, pendingPage == target else { return }
                    proxy.scrollTo(target, anchor: .top)
                }
            }
        }
        .id(index)
        .ignoresSafeArea(edges: .bottom)
    }

    private var endCard: some View {
        VStack(spacing: 14) {
            Text(index + 1 < chapters.count ? "Глава закончилась" : "Это последняя глава")
                .font(.subheadline).foregroundStyle(.white.opacity(0.7))
            if index + 1 < chapters.count {
                Button { go(1) } label: {
                    Label("Следующая глава", systemImage: "chevron.right.circle.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 14))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.pressable)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var topBar: some View {
        GlassGroup(spacing: 10) {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 17, weight: .semibold))
                    .frame(width: 46, height: 46)
                    .liquidGlass(Circle())
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(novel.displayTitle).font(.footnote.bold()).lineLimit(1)
                if let c = chapter {
                    Text("Том \(c.volume) · Глава \(c.number)").font(.caption2).opacity(0.7)
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .liquidGlass(Capsule())
            HStack(spacing: 0) {
                if !vertical {
                    Button { fillWidth.toggle() } label: {
                        Image(systemName: fillWidth ? "arrow.up.and.down.text.horizontal" : "arrow.up.left.and.down.right.magnifyingglass")
                            .frame(width: 42, height: 46)
                    }
                    .help(fillWidth ? "Страница целиком" : "По ширине окна")
                }
                Button { toggleFullscreenOnly() } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 42, height: 46)
                }
                .help("Полный экран (F)")
                Menu {
                    ForEach(DesktopVisionMode.allCases) { mode in
                        Button { openVision(mode) } label: { Label(mode.title, systemImage: mode.symbol) }
                    }
                    Divider()
                    Button { exportPage(shown) } label: { Label("Сохранить оригинал страницы", systemImage: "arrow.down.to.line") }
                        .disabled(exportBusy)
                } label: {
                    Image(systemName: "viewfinder").frame(width: 42, height: 46)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .help("Reader Vision")
                .accessibilityLabel("Инструменты Reader Vision")
                .disabled(!activeChapter)
                Button { showSettings = true } label: {
                    Image(systemName: "slider.horizontal.3")
                        .frame(width: 42, height: 46)
                }
                Button { showChapters = true } label: {
                    Image(systemName: "list.bullet").frame(width: 42, height: 46)
                }
            }
            .padding(.horizontal, 4)
            .liquidGlass(Capsule())
        }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    private func seek(_ p: Int) {
        guard activeChapter else { return }
        let n = min(max(p, 0), max(pages.count - 1, 0))
        if vertical {
            guard pendingPage != nil || n != scrollPage else { return }
            pendingPage = n
            current = n
            scrollPage = n
            jumpTick += 1
        } else {
            direction = n >= current ? 1 : -1
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { current = n }
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 4) {
            if vertical {
                HStack(spacing: 10) {
                    Button { setAuto(!autoOn) } label: {
                        Image(systemName: autoOn ? "pause.circle.fill" : "play.circle.fill").font(.title2)
                    }
                    Image(systemName: "tortoise.fill").font(.caption)
                    Slider(value: bind(\.speed, $autoSpeed), in: 15...240, step: 5).tint(Theme.accent)
                    Image(systemName: "hare.fill").font(.caption)
                    Text("\(Int(effSpeed))").font(.caption2.monospacedDigit()).frame(width: 28)
                }
                .padding(.horizontal, 16)
                if !autoNote.isEmpty {
                    Text(autoNote).font(.caption2).opacity(0.7)
                }
            }
            if pages.count > 1 {
                Slider(value: $sliderValue, in: 0...Double(pages.count - 1), step: 1) { editing in
                    sliding = editing
                    if !editing { seek(Int(sliderValue)) }
                }
                .tint(Theme.accent)
                .padding(.horizontal, 16)
                .onChange(of: shown) { _, v in
                    if !sliding { sliderValue = Double(min(v, pages.count - 1)) }
                }
                .onChange(of: pages.count) { _, _ in
                    sliderValue = Double(min(shown, max(pages.count - 1, 0)))
                }
                .onChange(of: sliderValue) { _, v in
                    if sliding { Haptics.select() }
                }
            }
            HStack {
                Button { go(-1) } label: { Image(systemName: "backward.end").frame(width: 48, height: 40) }
                    .disabled(index == 0)
                if !vertical {
                    Button { turn(-1) } label: { Image(systemName: "chevron.left").frame(width: 36, height: 40) }
                        .disabled(current == 0).help("Предыдущая страница (←)")
                }
                Spacer()
                Text(pages.isEmpty ? "…" : "\(sliding ? Int(sliderValue) + 1 : min(shown + 1, pages.count)) / \(pages.count)")
                    .font(.footnote.monospacedDigit())
                Spacer()
                Button { openComments() } label: {
                    Image(systemName: "bubble.left.and.bubble.right").frame(width: 40, height: 40)
                }
                .help("Комментарии к странице и главе")
                .accessibilityLabel("Комментарии")
                .disabled(!activeChapter)
                if !vertical {
                    Button { turn(1) } label: { Image(systemName: "chevron.right").frame(width: 36, height: 40) }
                        .disabled(current >= pages.count).help("Следующая страница (→)")
                }
                Button { go(1) } label: { Image(systemName: "forward.end").frame(width: 48, height: 40) }
                    .disabled(index + 1 >= chapters.count)
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 6)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .liquidGlass(RoundedRectangle(cornerRadius: 30, style: .continuous))
        .frame(maxWidth: 620)
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
    }

    private var readerSurface: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            Group {
            if activeChapter {
                if vertical { stripView }
                else { pagedView.id(index) }
            }
            }
            .modifier(GrayIf(on: effGray))
            if effDim > 0.001 {
                Color.black.opacity(effDim).ignoresSafeArea().allowsHitTesting(false)
            }
            if effWarm > 0.001 {
                Color(red: 1, green: 0.6, blue: 0.2).opacity(effWarm * 0.5).ignoresSafeArea().allowsHitTesting(false)
            }
            if loading {
                ProgressView().tint(.white)
            }
            if let e = error {
                VStack(spacing: 10) {
                    Text(e).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                    Button("Повторить") { Task { await load() } }
                }
                .padding(24)
            }

            VStack {
                if !chromeHidden { topBar.transition(.move(edge: .top).combined(with: .opacity)) }
                Spacer()
                if !chromeHidden { bottomBar.transition(.move(edge: .bottom).combined(with: .opacity)) }
            }
            if chromeHidden, autoOn, !autoNote.isEmpty {
                VStack {
                    Spacer()
                    Text(autoNote)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.black.opacity(0.5), in: Capsule())
                        .padding(.bottom, 44)
                }
                .allowsHitTesting(false)
            }
            // маленький счётчик страниц, пока меню скрыто
            if chromeHidden, showCounter, activeChapter {
                VStack {
                    Spacer()
                    Text("Страница \(min(shown + 1, pages.count))/\(pages.count)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .liquidGlass(Capsule())
                        .padding(.bottom, 10)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
    }

    private var observedSurface: some View {
        readerSurface
        .onGeometryChange(for: CGSize.self) { $0.size } action: { viewport = $0 }
        .onChange(of: shown) { _, _ in persistPos() }
        .onChange(of: renderSignature) { _, _ in if activeChapter && visionMode == nil { preload(from: shown) } }
    }

    private var readerKeyboard: some View {
        ZStack {
            ZStack {
                KeyShortcut(.leftArrow) { turn(-1) }
                KeyShortcut(.rightArrow) { turn(1) }
                KeyShortcut(.space) { if fillWidth { fillStep(1, page: true) } else { turn(1) } }
                KeyShortcut(.space, .shift) { if fillWidth { fillStep(-1, page: true) } else { turn(-1) } }
                KeyShortcut(.downArrow) { if fillWidth { fillStep(1, page: false) } }
                KeyShortcut(.upArrow) { if fillWidth { fillStep(-1, page: false) } }
                KeyShortcut(.pageDown) { if fillWidth { fillStep(1, page: true) } else { turn(1) } }
                KeyShortcut(.pageUp) { if fillWidth { fillStep(-1, page: true) } else { turn(-1) } }
                KeyShortcut(.home) { seek(0) }
                KeyShortcut(.end) { seek(pages.count - 1) }
            }
            .disabled(visionMode != nil || showSavePage || exportError != nil || vertical || loading || showComments || showSettings || showChapters)
            // F (код 3) работает и в русской раскладке
            KeyCodeShortcut(keyCode: 3, enabled: visionMode == nil && !showSavePage && exportError == nil && !loading && !showComments && !showSettings && !showChapters) {
                toggleFullscreenOnly()
            }
            .frame(width: 0, height: 0)
            ZStack {
                KeyShortcut(.downArrow) { scrollStep(1, page: false) }
                KeyShortcut(.upArrow) { scrollStep(-1, page: false) }
                KeyShortcut(.space) { scrollStep(1, page: true) }
                KeyShortcut(.space, .shift) { scrollStep(-1, page: true) }
                KeyShortcut(.pageDown) { scrollStep(1, page: true) }
                KeyShortcut(.pageUp) { scrollStep(-1, page: true) }
                KeyShortcut(.home) { seek(0) }
                KeyShortcut(.end) { seek(pages.count - 1) }
            }
            .disabled(visionMode != nil || showSavePage || exportError != nil || !vertical || loading || showComments || showSettings || showChapters)
            ZStack {
                KeyShortcut(.leftArrow, .command) { go(-1) }
                KeyShortcut(.rightArrow, .command) { go(1) }
                KeyShortcut(.escape) { if MacFullscreen.isOn { toggleFullscreenOnly() } else { dismiss() } }
            }
            .disabled(visionMode != nil || showSavePage || exportError != nil || showComments || showSettings || showChapters)
        }
    }

    private var readerShell: some View {
        observedSurface
        .background { readerKeyboard }
        .accessibilityHidden(visionMode != nil)
        .overlay { visionOverlay }
        .background(FullBleedWindow())
        .statusBarHidden(chromeHidden)
        .preferredColorScheme(.dark)
    }

    private var readerLifecycle: some View {
        readerShell
        .task(id: index) { await load() }
        .onChange(of: current) { _, v in
            Haptics.select()
            if visionMode == nil && !vertical && v < pages.count { preload(from: v) }
        }
        .onChange(of: scrollPage) { _, v in
            if visionMode == nil && vertical && v < pages.count { preload(from: v) }
        }
        .onChange(of: vertical) { _, v in
            guard activeChapter else { return }
            if v {
                let target = DesktopReaderPolicy.clamp(current, count: pages.count)
                if target > 0 { pendingPage = target; scrollPage = target; jumpTick += 1 }
                else { pendingPage = nil; scrollPage = 0 }
            } else {
                pendingPage = nil
                current = DesktopReaderPolicy.clamp(scrollPage, count: pages.count)
                if autoOn { setAuto(false) }
            }
            preload(from: shown)
        }
        .onChange(of: effSpeed) { _, v in scroller.speed = CGFloat(v) }
        .onChange(of: prefs) { _, v in
            if let d = try? JSONEncoder().encode(v) { UserDefaults.standard.set(d, forKey: "manga.tprefs.\(prefsSuffix)") }
        }
        .onChange(of: titleMode) { _, v in
            UserDefaults.standard.set(v, forKey: "manga.mode.\(prefsSuffix)")
        }
    }

    private var readerSheets: some View {
        readerLifecycle
        .macSheet(isPresented: $showSettings) {
            MangaReaderSettings(titleMode: $titleMode, defaultMode: $defaultMode, own: ownBinding,
                                anim: bind(\.anim, $anim), autoBG: bind(\.autoBG, $gAutoBG),
                                autoNext: bind(\.autoNext, $autoNext), speed: bind(\.speed, $autoSpeed),
                                dim: bind(\.dim, $gDim), warm: bind(\.warm, $gWarm), gray: bind(\.gray, $gGray), showCounter: $showCounter,
                                detected: autoVertical ? "лента" : "страницы")
        }
        .macSheet(isPresented: $showChapters) {
            MangaChapterPicker(chapters: chapters, current: index, readKey: readKey) { i in
                selectChapter(i)
            }
        }
        .macSheet(isPresented: $showComments) {
            if let c = chapter {
                ChapterCommentsView(novel: novel, chapter: c,
                                    page: min(shown + 1, max(pages.count, 1)), pageCount: pages.count,
                                    vm: commentsCache.vm(c, novel: novel, site: networkSite))
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
    }

    var body: some View {
        readerSheets
        .fileExporter(isPresented: $showSavePage, document: exportDocument, contentType: exportType,
                      defaultFilename: exportFilename) { outcome in
            exportDocument = nil
            exportTask = nil
            exportRequest = nil
            if case .failure(let error) = outcome, (error as NSError).code != NSUserCancelledError {
                exportError = error.localizedDescription
            }
        }
        .alert("Не удалось сохранить страницу", isPresented: Binding(
            get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK") { exportError = nil }
        } message: { Text(exportError ?? "") }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = Settings.bool("set.keepAwake", true) }
        .onDisappear {
            persistPos()
            ReadPosStore.shared.flush()
            UIApplication.shared.isIdleTimerDisabled = false
            preloadTask?.cancel()
            cancelPageExport()
            autoAdvanceTask?.cancel()
            scroller.stop()
            scroller.detach()
        }
    }

    @ViewBuilder
    private var visionOverlay: some View {
        if let mode = visionMode, activeChapter {
            DesktopReaderVision(pages: renderedPages, start: visionPage, mode: mode,
                                rtl: !autoVertical, exporting: exportBusy,
                                keyboardEnabled: !showSavePage && exportError == nil,
                                onPage: visionMoved, onClose: closeVision, onExport: exportPage)
        }
    }

    private func visionMoved(_ page: Int) {
        guard pages.indices.contains(page) else { return }
        visionPage = page
        persistPos()
    }

    private func openVision(_ mode: DesktopVisionMode) {
        guard activeChapter, !showComments, !showSettings, !showChapters else { return }
        persistPos()
        if autoOn { setAuto(false) }
        preloadTask?.cancel()
        visionPage = DesktopReaderPolicy.clamp(shown, count: pages.count)
        visionMode = mode
    }

    private func closeVision() {
        guard visionMode != nil else { return }
        let target = visionPage
        persistPos()
        visionMode = nil
        seek(target)
        preload(from: target)
    }

    private func cancelPageExport() {
        exportTask?.cancel()
        exportTask = nil
        exportRequest = nil
    }

    /// The file dialog is attached to this reader window. Capture the page
    /// and chapter before starting network activity; late results cannot
    /// present a dialog for a new chapter or a dismissed window.
    private func exportPage(_ index: Int) {
        guard activeChapter, !exportBusy, let chapterID = chapter?.id else { return }
        let pageIndex = DesktopReaderPolicy.clamp(index, count: pages.count)
        let page = pages[pageIndex]
        let request = UUID()
        exportRequest = request
        exportTask = Task { @MainActor in
            do {
                let original = try await MangaImageStore.shared.originalPage(for: page)
                guard !Task.isCancelled, exportRequest == request, chapter?.id == chapterID else { return }
                exportDocument = DesktopPageFileDocument(data: original.data)
                exportType = original.type
                let ext = original.type.preferredFilenameExtension ?? "image"
                exportFilename = "chapter-\(chapterID)-page-\(pageIndex + 1).\(ext)"
                exportRequest = nil
                exportTask = nil
                showSavePage = true
            } catch {
                guard !Task.isCancelled, exportRequest == request else { return }
                exportRequest = nil
                exportTask = nil
                exportError = error.localizedDescription
            }
        }
    }

    /// Единственная точка открытия комментариев — кнопка нижней панели.
    private func openComments() {
        guard activeChapter, !showComments else { return }
        Haptics.tap()
        showComments = true
    }

    private func scheduleHistory(_ ch: NovelChapter) {
        HistoryStore.forSite(networkSite).recordChapter(anime: novel, chapterID: ch.id, title: ch.title, site: networkSite)
    }

    private func load() async {
        let generation = UUID()
        loadGeneration = generation
        guard let ch = chapter, let slug = novel.slugUrl else {
            loading = false
            error = "Не удалось определить главу."
            return
        }
        preloadTask?.cancel()
        loadedChapterID = nil
        loading = true
        error = nil
        pages = []
        current = 0
        scrollPage = 0
        sliderValue = 0
        sliding = false
        pendingPage = nil
        let saved = ReadPosStore.shared.get(readKey)
        do {
            let result = try await MangaService.pages(slug: slug, chapter: ch, novelID: novel.id, site: networkSite)
            guard !Task.isCancelled, loadGeneration == generation, chapter?.id == ch.id else { return }
            guard !result.isEmpty else {
                error = "У главы нет страниц или она недоступна."
                loading = false
                return
            }
            let savedHere = saved.flatMap { $0.c == ch.id ? $0 : nil }
            let restored = DesktopReaderPolicy.restore(index: savedHere?.p ?? 0,
                                                       sourceID: savedHere?.mangaPageID,
                                                       sourceIDs: result.map(\.sourceID))
            pages = result
            current = restored
            scrollPage = restored
            sliderValue = Double(restored)
            pendingPage = vertical && restored > 0 ? restored : nil
            jumpTick += 1
            loadedChapterID = ch.id
            loading = false
            ReadStore.shared.mark(readKey, ch.id)
            SiteSync.view(novelID: novel.id, chapterID: ch.id, site: networkSite)
            scheduleHistory(ch)
            persistPos()
            preload(from: restored)
        } catch {
            guard !Task.isCancelled, loadGeneration == generation, chapter?.id == ch.id else { return }
            self.error = error.localizedDescription
            loading = false
        }
    }
}

private struct DesktopPageFrames: PreferenceKey {
    static var defaultValue: [Int: CGRect] { [:] }
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

/// Native perspective transition, without UIKit's page-curl renderer.
struct DesktopBookLeaf: ViewModifier, Animatable {
    var angle: Double
    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }
    let forward: Bool
    func body(content: Content) -> some View {
        content.rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0),
                                 anchor: forward ? .leading : .trailing, perspective: 0.55)
            .opacity(1 - min(abs(angle) / 110, 0.75))
    }
}

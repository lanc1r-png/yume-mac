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

struct MangaReaderView: View {
    let novel: Anime
    let chapters: [NovelChapter]
    private let networkSite: LibSite
    @State private var index: Int
    @State private var pages: [MangaPage] = []
    @State private var loading = true
    @State private var error: String?
    @State private var chromeHidden = false
    @State private var chapterAttempt = 0
    @State private var chapterLoadSlow = false
    @State private var chapterEndNotice = false
    @AppStorage("manga.mac.fill") private var fillWidth = false
    @AppStorage("manga.mac.strip.width") private var preferredStripWidth = 760.0
    @State private var stripZoomTarget: Int?
    @State private var stripZoomAnchor: CGFloat = 0
    @State private var stripZoomTick = 0
    private var stripWidth: CGFloat {
        DesktopReaderPolicy.stripWidth(preferred: preferredStripWidth, viewport: viewport.width)
    }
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
    @State private var pendingFraction: Double? = nil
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
    @AppStorage("manga.spread.rtl") private var spreadRTL = true
    @AppStorage("manga.spread.gap") private var spreadGap = 8.0
    @AppStorage("manga.spread.cover") private var spreadCover = false
    @AppStorage("manga.spread.binding") private var bookBinding = false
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
    // Old per-title mode keys remain readable for existing custom profiles.
    private var effectiveMode: String {
        own ? (prefs.readingMode ?? (titleMode == "auto" ? defaultMode : titleMode)) : defaultMode
    }
    private var readingModeBinding: Binding<String> {
        Binding(get: { effectiveMode }, set: { value in
            if own { prefs.readingMode = value }
            else { defaultMode = value }
        })
    }
    private var effectiveRTL: Bool { own ? (prefs.spreadRTL ?? spreadRTL) : spreadRTL }
    private var configuredGap: Double { own ? (prefs.spreadGap ?? spreadGap) : spreadGap }
    private var effectiveBinding: Bool { own ? (prefs.spreadBinding ?? bookBinding) : bookBinding }
    private var effectiveGap: CGFloat { DesktopReaderPolicy.spreadGutterWidth(gap: configuredGap, binding: effectiveBinding) }
    private var effectiveCover: Bool { own ? (prefs.spreadCover ?? spreadCover) : spreadCover }

    private func spreadBinding<T>(_ path: WritableKeyPath<MangaTitlePrefs, T?>, _ global: Binding<T>) -> Binding<T> {
        Binding(get: { own ? (prefs[keyPath: path] ?? global.wrappedValue) : global.wrappedValue },
                set: { value in if own { prefs[keyPath: path] = value } else { global.wrappedValue = value } })
    }

    private var doublePage: Bool { effectiveMode == "spread" }
    private var spreadPlan: [ClosedRange<Int>] {
        DesktopReaderPolicy.spreads(ratios: pages.map(\.ratio), firstPageAlone: effectiveCover)
    }
    private var currentSpread: ClosedRange<Int>? {
        DesktopReaderPolicy.spread(containing: current, in: spreadPlan)
    }
    private var widthFillActive: Bool { !doublePage && fillWidth }
    private var pageCounter: String {
        guard !pages.isEmpty else { return "…" }
        if sliding { return "\(Int(sliderValue) + 1) / \(pages.count)" }
        if doublePage, let range = currentSpread, range.lowerBound != range.upperBound {
            return "\(range.lowerBound + 1)–\(range.upperBound + 1) / \(pages.count)"
        }
        return "\(min(shown + 1, pages.count)) / \(pages.count)"
    }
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
                        prefs.readingMode = defaultMode
                        prefs.spreadRTL = spreadRTL; prefs.spreadGap = spreadGap; prefs.spreadCover = spreadCover
                        prefs.spreadBinding = bookBinding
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
    private var visionRenderedPages: [MangaPage] {
        pages.map { $0.rendered(viewport: viewport, scale: displayScale, fit: true) }
    }
    private var renderSignature: [CGFloat] {
        if doublePage, let range = currentSpread {
            return range.map { render(pages[$0]).pxWidth }
        }
        guard pages.indices.contains(shown) else { return [] }
        return [render(pages[shown]).pxWidth]
    }

    private func render(_ p: MangaPage) -> MangaPage {
        if vertical { return p.renderedStrip() }
        let paired = doublePage && (DesktopReaderPolicy.spread(containing: p.id, in: spreadPlan).map { $0.lowerBound != $0.upperBound } ?? false)
        let size = paired ? DesktopReaderPolicy.spreadSlot(viewport: viewport, gap: effectiveGap) : viewport
        return p.rendered(viewport: size, scale: displayScale, fit: !vertical && !widthFillActive)
    }

    private func persistPos(at page: Int? = nil) {
        guard !pages.isEmpty, let ch = chapter, activeChapter, visionMode != nil || (pendingPage == nil && stripZoomTarget == nil) else { return }
        let strip = vertical && visionMode == nil && page == nil
        let top = strip ? scroller.stripFrames.filter { $0.value.height > 0 && $0.value.minY <= 0 && $0.value.maxY > 0 }.keys.min() : nil
        let n = DesktopReaderPolicy.clamp(page ?? (visionMode != nil ? visionPage : (top ?? shown)), count: pages.count)
        let pct = pages.count > 1 ? n * 100 / (pages.count - 1) : 100
        let fraction: Double? = strip ? scroller.stripFrames[n].map {
            min(0.999999, MediaContinuityPolicy.fraction(Double(-$0.minY / max($0.height, 1))))
        } : nil
        ReadPosStore.shared.set(readKey, ReadPos(c: ch.id, p: n, b: 0, pct: pct, t: Int(Date().timeIntervalSince1970),
                                               n: pages.count, mangaPageID: pages[n].sourceID,
                                               continuitySourcePage: pages[n].sourcePage, continuityFraction: fraction))
    }

    private var vertical: Bool {
        switch effectiveMode {
        case "scroll": return true
        case "pages", "spread": return false
        default: return autoVertical
        }
    }

    private func go(_ delta: Int) {
        let n = index + delta
        guard chapters.indices.contains(n) else { return }
        selectChapter(n)
    }

    private func selectChapter(_ newIndex: Int, completedCurrent: Bool = false) {
        guard visionMode == nil, chapters.indices.contains(newIndex), newIndex != index else { return }
        persistPos(at: completedCurrent ? pages.count - 1 : nil)
        chapterEndNotice = false
        chapterLoadSlow = false
        error = nil
        cancelPageExport()
        autoAdvanceTask?.cancel()
        preloadTask?.cancel()
        loadGeneration = UUID()
        loadedChapterID = nil
        loading = true
        pendingPage = nil
        pendingFraction = nil
        stripZoomTarget = nil
        scroller.stripFrames = [:]
        scroller.readyStripPages.removeAll()
        scroller.scrollView = nil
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
        let action = DesktopReaderPolicy.pagedTurn(from: current, delta: delta, count: pages.count,
            spreadPlan: doublePage ? spreadPlan : nil, hasNextChapter: chapters.indices.contains(index + 1))
        switch action {
        case .stay: return
        case .page(let n):
            chapterEndNotice = false
            direction = delta > 0 ? 1 : -1
            withAnimation(reduceMotion ? nil : .easeInOut(duration: effAnim == "book" ? 0.32 : 0.22)) { current = n }
        case .nextChapter:
            selectChapter(index + 1, completedCurrent: true)
        case .finished:
            current = pages.count - 1
            persistPos(at: current)
            chapterEndNotice = true
        }
    }

    private func pagesReady() -> Bool {
        guard !pages.isEmpty else { return false }
        let lo = min(max(scrollPage, 0), pages.count - 1)
        let hi = min(lo + 1, pages.count - 1)
        for k in lo...hi {
            let p = render(pages[k])
            if !scroller.readyStripPages.contains(k) && ImageCache.shared.object(forKey: p.cacheKey) == nil { return false }
        }
        return true
    }

    private var stripAtRealEnd: Bool {
        guard let last = pages.last, let sv = scroller.scrollView else { return false }
        return DesktopReaderPolicy.stripEndReached(lastFrame: scroller.stripFrames[last.id],
            viewport: sv.contentView.bounds.height, ready: scroller.readyStripPages.contains(last.id))
    }

    private func setAuto(_ on: Bool) {
        autoOn = on
        if on {
            scroller.speed = CGFloat(effSpeed)
            scroller.canAdvance = { activeChapter && pendingPage == nil && stripZoomTarget == nil && !showSettings && !showComments && !showChapters && pagesReady() }
            scroller.onEnd = {
                guard activeChapter, stripAtRealEnd else { return false }
                let chapterID = chapter?.id
                autoAdvanceTask?.cancel()
                autoAdvanceTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    guard !Task.isCancelled, autoOn, chapter?.id == chapterID,
                          scroller.isAtBottom, stripAtRealEnd, !showComments, !showSettings, !showChapters else {
                        scroller.rearmEnd()
                        return
                    }
                    if effAutoNext && index + 1 < chapters.count {
                        selectChapter(index + 1, completedCurrent: true)
                    } else {
                        persistPos(at: pages.count - 1)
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

    private func revealChrome() {
        if autoOn { setAuto(false) }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { chromeHidden = false }
    }

    private func retryChapter() {
        loadGeneration = UUID()
        error = nil
        loading = true
        chapterLoadSlow = false
        chapterAttempt += 1
        revealChrome()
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
        let anchor = doublePage ? (DesktopReaderPolicy.spread(containing: start, in: spreadPlan)?.lowerBound ?? start) : start
        let plan = DesktopReaderPolicy.prefetch(page: anchor, count: pages.count, expensive: DownloadManager.shared.expensive)
        let near = vertical ? Array(plan.near.prefix(2)) : plan.near
        let disk = vertical ? Array(plan.near.dropFirst(2)) + plan.disk : plan.disk
        // Only render the small prefetch window, not a copy of the entire chapter.
        let nearPages = near.map { render(pages[$0]) }
        let diskPages = disk.map { render(pages[$0]) }
        preloadTask = Task {
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            for page in nearPages {
                guard !Task.isCancelled else { return }
                _ = await MangaImageStore.shared.image(for: page)
            }
            for page in diskPages {
                guard !Task.isCancelled else { return }
                await MangaImageStore.shared.warm(page)
            }
        }
    }

    private var fillView: some View {
        ScrollView(.vertical) {
            Group {
                if pages.indices.contains(current) {
                    MangaPageView(page: render(pages[current]), vertical: true, autoBG: effAutoBG, onTap: handleTap, onUnavailableTap: revealChrome)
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

    /// Down/Up, Space and the visible buttons move through the strip by
    /// nearly a viewport, never jumping from one long source image to another.
    private func scrollStep(_ dir: CGFloat) {
        guard activeChapter, vertical, pendingPage == nil, stripZoomTarget == nil else { return }
        guard let sv = scroller.scrollView, let doc = sv.documentView else { return }
        if autoOn { setAuto(false) }
        let clip = sv.contentView
        guard let readingOffset = scroller.readingOffset else { return }
        let action = DesktopReaderPolicy.stripStep(offset: readingOffset,
            viewport: clip.bounds.height, document: doc.frame.height, forward: dir > 0,
            hasNextChapter: chapters.indices.contains(index + 1))
        switch action {
        case .stay: return
        case .nextChapter:
            // Do not skip a failed/unloaded final page.
            guard stripAtRealEnd else { revealChrome(); return }
            selectChapter(index + 1, completedCurrent: true)
        case .finished:
            guard stripAtRealEnd else { revealChrome(); return }
            persistPos(at: pages.count - 1)
            chapterEndNotice = true
        case .scroll(let y):
            chapterEndNotice = false
            // Direct clip scrolling is deterministic even for rapid key repeats.
            scroller.scroll(toReadingOffset: y)
        }
    }

    private func changeStripWidth(_ preferred: Double) {
        guard preferred.isFinite, pendingPage == nil else { return }
        let next = min(max(preferred, 360), 1800)
        let nextWidth = DesktopReaderPolicy.stripWidth(preferred: next, viewport: viewport.width)
        guard nextWidth != stripWidth else { preferredStripWidth = next; return }
        if autoOn { setAuto(false) }
        if activeChapter, let frame = scroller.stripFrames[shown] {
            stripZoomAnchor = DesktopReaderPolicy.stripZoomAnchor(frame: frame, viewport: viewport.height,
                                                                 widthRatio: nextWidth / stripWidth)
            stripZoomTarget = shown
            stripZoomTick += 1
        }
        preferredStripWidth = next
    }

    private var stripZoomControls: some View {
        HStack(spacing: 0) {
            Button { changeStripWidth(Double(stripWidth) - 100) } label: {
                Image(systemName: "minus.magnifyingglass").frame(width: 38, height: 46)
            }
            .help("Уменьшить ширину ленты")
            .accessibilityLabel("Уменьшить ширину ленты")
            .disabled(stripWidth <= 360 || viewport.width <= 360)
            Menu {
                Button("Удобная ширина (760 пт)") { changeStripWidth(760) }
                Button("По ширине окна") { changeStripWidth(Double(viewport.width)) }
                Divider()
                ForEach([480, 600, 900, 1200, 1600], id: \.self) { width in
                    Button("\(width) пт") { changeStripWidth(Double(width)) }
                        .disabled(CGFloat(width) > viewport.width)
                }
            } label: {
                Text("\(Int(stripWidth)) пт").font(.caption.monospacedDigit())
                    .frame(minWidth: 48, minHeight: 46)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .help("Ширина ленты · исходное качество в пределах лимита памяти")
            Button { changeStripWidth(Double(stripWidth) + 100) } label: {
                Image(systemName: "plus.magnifyingglass").frame(width: 38, height: 46)
            }
            .help("Увеличить ширину ленты")
            .accessibilityLabel("Увеличить ширину ленты")
            .disabled(stripWidth >= min(1800, viewport.width))
        }
    }

    /// Прокрутка внутри страницы; дошли до края — следующая или предыдущая страница.
    private func fillStep(_ dir: CGFloat, page: Bool) {
        guard activeChapter else { return }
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

    /// Tap zones are evaluated across the entire spread, not twice on each page.
    private func handleSpreadTap(page: Int, slot: Int, slots: Int, x: CGFloat) {
        let whole = (CGFloat(slot) + x) / CGFloat(max(slots, 1))
        if Settings.bool("manga.tapzones", true) && (whole < 0.3 || whole > 0.7) {
            handleTap(whole)
        } else {
            current = page
            withAnimation(.easeInOut(duration: 0.2)) { chromeHidden.toggle() }
        }
    }

    private func spreadPage(_ id: Int, slot: Int, slots: Int) -> some View {
        MangaPageView(page: render(pages[id]), autoBG: effAutoBG,
                      onTap: { x in handleSpreadTap(page: id, slot: slot, slots: slots, x: x) },
                      onTurn: turn, onUnavailableTap: revealChrome)
    }

    private func spreadWidth(_ page: MangaPage, slot: CGSize) -> CGFloat {
        let ratio = page.ratio > 0 && page.ratio.isFinite ? page.ratio : 1.5
        return max(1, min(slot.width, slot.height / ratio))
    }

    private func spreadView(_ range: ClosedRange<Int>) -> some View {
        let visual = DesktopReaderPolicy.visualPages(range, rightToLeft: effectiveRTL)
        return GeometryReader { geo in
            if visual.count == 1, let id = visual.first {
                spreadPage(id, slot: 0, slots: 1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let slot = DesktopReaderPolicy.spreadSlot(viewport: geo.size, gap: effectiveGap)
                let commonHeight = visual.map { id -> CGFloat in
                    let ratio = pages[id].ratio > 0 && pages[id].ratio.isFinite ? pages[id].ratio : 1.5
                    return min(slot.height, spreadWidth(pages[id], slot: slot) * ratio)
                }.min() ?? slot.height
                HStack(spacing: 0) {
                    ForEach(visual.indices, id: \.self) { position in
                        let id = visual[position]
                        spreadPage(id, slot: position, slots: visual.count)
                            .frame(width: spreadWidth(pages[id], slot: slot), height: slot.height)
                            .clipped()
                            .id(id)
                        if position == 0, effectiveGap > 0 {
                            MangaSpreadGutter(binding: effectiveBinding)
                                .frame(width: effectiveGap, height: commonHeight)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var pagedView: some View {
        ZStack {
            Group {
                if doublePage {
                    if let range = currentSpread { spreadView(range) }
                } else if widthFillActive {
                    fillView
                } else if current < pages.count {
                    MangaPageView(page: render(pages[current]), autoBG: effAutoBG, onTap: handleTap, onTurn: turn, onUnavailableTap: revealChrome)
                }
            }
            .id(doublePage ? (currentSpread?.lowerBound ?? current) : current)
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
                            let generation = loadGeneration
                            MangaPageView(page: render(p), vertical: true, autoBG: effAutoBG, onTap: handleTap,
                                          onUnavailableTap: revealChrome, onStripReady: { ready in
                                guard loadGeneration == generation else { return }
                                if ready { scroller.readyStripPages.insert(p.id) }
                                else { scroller.readyStripPages.remove(p.id) }
                            })
                                .id(p.id)
                                .background(GeometryReader { frame in
                                    Color.clear.preference(key: DesktopPageFrames.self,
                                        value: [p.id: frame.frame(in: .named("desktop-reader-strip"))])
                                })
                        }
                    }
                    .frame(width: DesktopReaderPolicy.stripWidth(preferred: preferredStripWidth, viewport: geo.size.width))
                    .frame(maxWidth: .infinity)
                    .background(ScrollFinder { scroller.scrollView = $0 })
                }
                .coordinateSpace(name: "desktop-reader-strip")
                .onPreferenceChange(DesktopPageFrames.self) { frames in
                    scroller.stripFrames = frames
                    guard activeChapter, stripZoomTarget == nil else { return }
                    if let target = pendingPage {
                        guard let frame = frames[target], frame.maxY > 0, frame.minY < geo.size.height else { return }
                        if let fraction = pendingFraction, fraction > 0, let offset = scroller.readingOffset {
                            // Align the selected source-image point to the viewport top,
                            // not a screen-relative SwiftUI anchor.
                            scroller.scroll(toReadingOffset: offset + frame.minY + frame.height * CGFloat(min(0.999999, max(0, fraction))))
                            pendingFraction = nil
                            pendingPage = nil
                            scrollPage = target
                            return // wait for actual new geometry before persisting
                        }
                        pendingFraction = nil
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
                .simultaneousGesture(MagnifyGesture().onEnded { value in
                    changeStripWidth(Double(stripWidth * value.magnification))
                })
                .task(id: stripZoomTick) {
                    guard let target = stripZoomTarget else { return }
                    let anchor = UnitPoint(x: 0.5, y: stripZoomAnchor)
                    let chapterID = chapter?.id
                    await Task.yield()
                    guard !Task.isCancelled, chapter?.id == chapterID else { return }
                    proxy.scrollTo(target, anchor: anchor)
                    try? await Task.sleep(nanoseconds: 160_000_000)
                    guard !Task.isCancelled, chapter?.id == chapterID, stripZoomTarget == target else { return }
                    proxy.scrollTo(target, anchor: anchor)
                    stripZoomTarget = nil
                    scrollPage = target
                    persistPos()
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

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 17, weight: .semibold))
                    .frame(width: 46, height: 46)
                    .readerChrome(Circle())
            }
            .help("Закрыть читалку (Esc)")
            .accessibilityLabel("Закрыть читалку")
            VStack(alignment: .leading, spacing: 2) {
                Text(novel.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(1)
                if let c = chapter {
                    Text("Том \(c.volume) · Глава \(c.number)").font(.caption).foregroundStyle(.white.opacity(0.85))
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: 360, minHeight: 46, alignment: .leading)
            .readerChrome(Capsule())
            Spacer(minLength: 8)
            HStack(spacing: 0) {
                if vertical {
                    stripZoomControls
                } else if !doublePage {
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
            .readerChrome(Capsule())
        }
        .buttonStyle(.plain)
        .tint(.white)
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
            stripZoomTarget = nil
            guard pendingPage != nil || n != scrollPage else { return }
            pendingFraction = nil
            pendingPage = n
            current = n
            scrollPage = n
            jumpTick += 1
        } else {
            direction = n >= current ? 1 : -1
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { current = n }
        }
    }

    private var modeSymbol: String {
        if doublePage { return "book.pages" }
        return vertical ? "arrow.up.and.down.text.horizontal" : "doc"
    }

    private var quickReadingMode: some View {
        Menu {
            Toggle("Только этот тайтл", isOn: ownBinding)
            Divider()
            ForEach(["auto", "pages", "spread", "scroll"], id: \.self) { value in
                Button {
                    readingModeBinding.wrappedValue = value
                } label: {
                    let name = value == "auto" ? "Авто" : value == "pages" ? "Одна страница" : value == "spread" ? "Две страницы" : "Лента"
                    if effectiveMode == value { Label(name, systemImage: "checkmark") }
                    else { Text(name) }
                }
            }
            if doublePage {
                Divider()
                Button {
                    spreadBinding(\.spreadRTL, $spreadRTL).wrappedValue = !effectiveRTL
                } label: {
                    Label(effectiveRTL ? "Переключить слева направо" : "Переключить справа налево", systemImage: "arrow.left.arrow.right")
                }
                Toggle("Книжный переплёт", isOn: spreadBinding(\.spreadBinding, $bookBinding))
                Menu("Зазор между страницами") {
                    ForEach([0, 4, 8, 16, 24], id: \.self) { gap in
                        Button {
                            spreadBinding(\.spreadGap, $spreadGap).wrappedValue = Double(gap)
                        } label: {
                            let name = gap == 0 ? "Без зазора" : "\(gap) пт"
                            if configuredGap == Double(gap) { Label(name, systemImage: "checkmark") }
                            else { Text(name) }
                        }
                    }
                }
            }
            Divider()
            Button("Настройки читалки…") { showSettings = true }
        } label: {
            Image(systemName: modeSymbol).frame(width: 40, height: 40)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help("Режим чтения")
        .accessibilityLabel("Режим чтения")
    }

    @ViewBuilder
    private var pageCounterView: some View {
        if doublePage, let range = currentSpread, range.lowerBound != range.upperBound {
            Menu {
                ForEach(Array(range), id: \.self) { page in
                    Button { seek(page) } label: {
                        if current == page { Label("Страница \(page + 1)", systemImage: "checkmark") }
                        else { Text("Страница \(page + 1)") }
                    }
                }
            } label: {
                Text(pageCounter).font(.footnote.monospacedDigit())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .help("Выбрать страницу для Reader Vision, комментариев и сохранения")
        } else {
            Text(pageCounter).font(.footnote.monospacedDigit())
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
                if vertical {
                    Button { scrollStep(-1) } label: { Image(systemName: "chevron.up").frame(width: 36, height: 40) }
                        .disabled(!activeChapter).help("Прокрутить вверх (↑)")
                        .accessibilityLabel("Прокрутить вверх")
                } else {
                    Button { turn(-1) } label: { Image(systemName: "chevron.left").frame(width: 36, height: 40) }
                        .disabled((doublePage ? (currentSpread?.lowerBound ?? current) : current) == 0)
                        .help(doublePage ? "Предыдущий разворот (←)" : "Предыдущая страница (←)")
                }
                Spacer()
                pageCounterView
                quickReadingMode
                Spacer()
                Button { openComments() } label: {
                    Image(systemName: "bubble.left.and.bubble.right").frame(width: 40, height: 40)
                }
                .help("Комментарии к странице и главе")
                .accessibilityLabel("Комментарии")
                .disabled(!activeChapter)
                if vertical {
                    Button { scrollStep(1) } label: { Image(systemName: "chevron.down").frame(width: 36, height: 40) }
                        .disabled(!activeChapter).help("Прокрутить вниз / следующая глава (↓)")
                        .accessibilityLabel("Прокрутить вниз")
                } else {
                    Button { turn(1) } label: { Image(systemName: "chevron.right").frame(width: 36, height: 40) }
                        .disabled(!activeChapter).help(doublePage ? "Следующий разворот или глава (→)" : "Следующая страница или глава (→)")
                }
                Button { go(1) } label: { Image(systemName: "forward.end").frame(width: 48, height: 40) }
                    .disabled(index + 1 >= chapters.count)
            }
        }
        .buttonStyle(.plain)
        .tint(.white)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 6)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .readerChrome(RoundedRectangle(cornerRadius: 30, style: .continuous))
        .frame(maxWidth: 620)
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
    }

    private var chapterUnavailable: some View {
        VStack(spacing: 12) {
            if loading {
                ProgressView().tint(.white)
                Text(chapterLoadSlow ? "Загрузка занимает больше времени" : "Загрузка главы…")
                    .font(.subheadline)
            } else {
                Image(systemName: "exclamationmark.circle").font(.title2)
                Text("Не удалось загрузить главу").font(.headline)
                if let error {
                    Text(error).font(.caption).foregroundStyle(.white.opacity(0.8))
                        .multilineTextAlignment(.center).lineLimit(4)
                }
            }
            HStack {
                Button("Показать меню") { revealChrome() }
                if !loading || chapterLoadSlow { Button("Повторить") { retryChapter() } }
                Button("Закрыть") { dismiss() }
            }
            .buttonStyle(.bordered)
            .tint(.white)
        }
        .foregroundStyle(.white)
        .padding(24)
        .frame(maxWidth: 460)
        .task(id: chapterAttempt) {
            guard loading else { return }
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled, loading else { return }
            chapterLoadSlow = true
        }
    }

    private var readerSurface: some View {
        ZStack {
            Color.black.ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { revealChrome() }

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
            if loading || error != nil { chapterUnavailable }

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
            if chapterEndNotice {
                VStack {
                    Spacer()
                    Text("Это последняя доступная глава")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .readerChrome(Capsule())
                        .padding(.bottom, chromeHidden ? 48 : 110)
                }
                .allowsHitTesting(false)
                .task {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    if !Task.isCancelled { chapterEndNotice = false }
                }
            }
            // маленький счётчик страниц, пока меню скрыто
            if chromeHidden, showCounter, activeChapter {
                VStack {
                    Spacer()
                    Text(pageCounter)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .readerChrome(Capsule())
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
                KeyShortcut(.space) { if widthFillActive { fillStep(1, page: true) } else { turn(1) } }
                KeyShortcut(.space, .shift) { if widthFillActive { fillStep(-1, page: true) } else { turn(-1) } }
                KeyShortcut(.downArrow) { if widthFillActive { fillStep(1, page: false) } }
                KeyShortcut(.upArrow) { if widthFillActive { fillStep(-1, page: false) } }
                KeyShortcut(.pageDown) { if widthFillActive { fillStep(1, page: true) } else { turn(1) } }
                KeyShortcut(.pageUp) { if widthFillActive { fillStep(-1, page: true) } else { turn(-1) } }
                KeyShortcut(.home) { seek(0) }
                KeyShortcut(.end) { seek(pages.count - 1) }
            }
            .disabled(visionMode != nil || showSavePage || exportError != nil || vertical || loading || showComments || showSettings || showChapters)
            // F (код 3) работает и в русской раскладке
            KeyCodeShortcut(keyCode: 3, enabled: visionMode == nil && !showSavePage && exportError == nil && !showComments && !showSettings && !showChapters) {
                toggleFullscreenOnly()
            }
            .frame(width: 0, height: 0)
            KeyCodeShortcut(keyCode: 4, enabled: visionMode == nil && !showSavePage && exportError == nil && !showComments && !showSettings && !showChapters) {
                revealChrome()
            }
            .frame(width: 0, height: 0)
            ZStack {
                KeyShortcut(.downArrow) { scrollStep(1) }
                KeyShortcut(.upArrow) { scrollStep(-1) }
                KeyShortcut(.space) { scrollStep(1) }
                KeyShortcut(.space, .shift) { scrollStep(-1) }
                KeyShortcut(.pageDown) { scrollStep(1) }
                KeyShortcut(.pageUp) { scrollStep(-1) }
                KeyShortcut(.home) { seek(0) }
                KeyShortcut(.end) { seek(pages.count - 1) }
            }
            .disabled(visionMode != nil || showSavePage || exportError != nil || !vertical || loading || showComments || showSettings || showChapters)
            ZStack {
                KeyShortcut(.leftArrow, .command) { go(-1) }
                KeyShortcut(.rightArrow, .command) { go(1) }
                KeyShortcut(.escape) {
                    if MacFullscreen.isOn { toggleFullscreenOnly() }
                    else if chromeHidden { revealChrome() }
                    else { dismiss() }
                }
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
        .task(id: "\(index)-\(chapterAttempt)") { await load() }
        .onChange(of: current) { _, v in
            Haptics.select()
            if visionMode == nil && !vertical && v < pages.count { preload(from: v) }
        }
        .onChange(of: scrollPage) { _, v in
            if visionMode == nil && vertical && v < pages.count { preload(from: v) }
        }
        .onChange(of: vertical) { _, v in
            guard activeChapter else { return }
            pendingFraction = nil
            if v {
                let target = DesktopReaderPolicy.clamp(current, count: pages.count)
                if target > 0 { pendingPage = target; scrollPage = target; jumpTick += 1 }
                else { pendingPage = nil; scrollPage = 0 }
            } else {
                pendingPage = nil
                scroller.readyStripPages.removeAll()
                stripZoomTarget = nil
                current = DesktopReaderPolicy.clamp(scrollPage, count: pages.count)
                if autoOn { setAuto(false) }
            }
            preload(from: shown)
        }
        .onChange(of: doublePage) { _, _ in
            if activeChapter && visionMode == nil { preload(from: shown) }
        }
        .onChange(of: effectiveCover) { _, _ in
            if doublePage && activeChapter && visionMode == nil { preload(from: shown) }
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
        .macSheet(isPresented: $showSettings, showsClose: false) {
            MangaReaderSettings(mode: readingModeBinding, own: ownBinding,
                                spreadRTL: spreadBinding(\.spreadRTL, $spreadRTL),
                                spreadGap: spreadBinding(\.spreadGap, $spreadGap),
                                bookBinding: spreadBinding(\.spreadBinding, $bookBinding),
                                spreadCover: spreadBinding(\.spreadCover, $spreadCover),
                                anim: bind(\.anim, $anim), autoBG: bind(\.autoBG, $gAutoBG),
                                autoNext: bind(\.autoNext, $autoNext), speed: bind(\.speed, $autoSpeed),
                                dim: bind(\.dim, $gDim), warm: bind(\.warm, $gWarm), gray: bind(\.gray, $gGray), showCounter: $showCounter,
                                detected: autoVertical ? "лента" : "страницы")
        }
        .macSheet(isPresented: $showChapters, showsClose: false) {
            MangaChapterPicker(chapters: chapters, current: index, readKey: readKey) { i in
                selectChapter(i)
            }
        }
        .macSheet(isPresented: $showComments, showsClose: false) {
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
        .modifier(EcosystemReaderGuard())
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
            DesktopReaderVision(pages: visionRenderedPages, start: visionPage, mode: mode,
                                rtl: doublePage ? effectiveRTL : !autoVertical, exporting: exportBusy,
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
        chapterLoadSlow = false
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
        pendingFraction = nil
        stripZoomTarget = nil
        scroller.stripFrames = [:]
        scroller.readyStripPages.removeAll()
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
            let portable = MediaContinuityPolicy.ordinalIndex(savedHere?.continuitySourcePage, sourcePages: result.map(\.sourcePage))
            let restored = portable ?? DesktopReaderPolicy.restore(index: savedHere?.p ?? 0,
                                                       sourceID: savedHere?.mangaPageID,
                                                       sourceIDs: result.map(\.sourceID))
            pages = result
            current = restored
            scrollPage = restored
            sliderValue = Double(restored)
            pendingFraction = vertical ? savedHere?.continuityFraction.map(MediaContinuityPolicy.fraction) : nil
            pendingPage = vertical && (restored > 0 || (pendingFraction ?? 0) > 0) ? restored : nil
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

private extension View {
    func readerChrome<S: InsettableShape>(_ shape: S) -> some View {
        background(Color(red: 0.10, green: 0.10, blue: 0.12).opacity(0.97), in: shape)
            .overlay {
                shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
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

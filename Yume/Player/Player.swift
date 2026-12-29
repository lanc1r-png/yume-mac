import SwiftUI
import AVKit
import AVFoundation
import Foundation
import WebKit
import Security
import Network
import MediaPlayer
import Combine
import ImageIO
import CoreImage
import UniformTypeIdentifiers
import PhotosUI
#if os(macOS)
import AppKit
#endif

// MARK: - Player
/// Web providers retain their own controls. Only actual video time is reported.
struct WebPlayerView: NSViewRepresentable {
    let url: URL
    var onProgress: (Double, Double) -> Void

    final class Coordinator: NSObject, WKScriptMessageHandler {
        var loaded: URL?
        var onProgress: ((Double, Double) -> Void)?
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            guard let values = m.body as? [Double], values.count == 2,
                  DesktopPlaybackPolicy.webProgress(values[0], duration: values[1]) else { return }
            onProgress?(values[0], values[1])
        }
    }

    static let progressScript = """
    (function(){
      if (window.__yumeProgress) return; window.__yumeProgress = true;
      var last = 0;
      function report(v, force) {
        if (!v || v.tagName !== 'VIDEO' || v.readyState < 2) return;
        if (!force && (v.paused || Date.now() - last < 5000)) return;
        if (!Number.isFinite(v.duration) || v.duration < 60 || !Number.isFinite(v.currentTime)) return;
        last = Date.now();
        try { window.webkit.messageHandlers.yumeProgress.postMessage([v.currentTime, v.duration]); } catch(e) {}
      }
      document.addEventListener('timeupdate', function(e){ report(e.target, false); }, true);
      document.addEventListener('pause', function(e){ report(e.target, true); }, true);
      document.addEventListener('ended', function(e){ report(e.target, true); }, true);
    })();
    """

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(context.coordinator, name: "yumeProgress")
        cfg.userContentController.addUserScript(WKUserScript(source: Self.progressScript,
            injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let v = WKWebView(frame: .zero, configuration: cfg)
        v.customUserAgent = Kodik.ua
        return v
    }

    func updateNSView(_ v: WKWebView, context: Context) {
        context.coordinator.onProgress = onProgress
        guard context.coordinator.loaded != url else { return }
        context.coordinator.loaded = url
        let escaped = url.absoluteString.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
        <style>html,body{margin:0;height:100%;background:#000}
        iframe{position:absolute;inset:0;width:100%;height:100%;border:0}</style></head>
        <body><iframe src="\(escaped)" allow="autoplay; fullscreen; picture-in-picture" allowfullscreen></iframe></body></html>
        """
        v.loadHTMLString(html, baseURL: URL(string: "https://animelib.org/"))
    }

    static func dismantleNSView(_ v: WKWebView, coordinator: Coordinator) {
        coordinator.onProgress = nil
        v.configuration.userContentController.removeScriptMessageHandler(forName: "yumeProgress")
        v.stopLoading()
        v.loadHTMLString("", baseURL: nil)
    }
}

/// One AVPlayerView stays mounted for both ordinary and fullscreen playback.
struct DesktopAVPlayer: NSViewRepresentable {
    let player: AVPlayer
    var systemControls = false
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = systemControls ? .floating : .none
        view.videoGravity = .resizeAspect
        view.allowsPictureInPicturePlayback = true
        view.showsFullScreenToggleButton = false
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
        let style: AVPlayerViewControlsStyle = systemControls ? .floating : .none
        if view.controlsStyle != style { view.controlsStyle = style }
    }
}

/// One controller per actual host window. No global key-window targeting or
/// replacement AVPlayer/WKWebView when the window enters fullscreen.
@MainActor
private final class AnimeWindowState: ObservableObject {
    @Published private(set) var fullscreen = false
    @Published private(set) var visible = true
    private(set) weak var window: NSWindow?
    private var lastActivity = ProcessInfo.processInfo.systemUptime
    private var hovering: Set<String> = []
    private var scrubbing = false
    private var lastToggle: Double = -10
    private var transitionUntil: Double = -10
    private var transitionTarget: Bool?
    private struct ChromeSnapshot {
        let fullSize: Bool
        let title: NSWindow.TitleVisibility
        let transparent: Bool
        let toolbarVisible: Bool?
        let buttons: [(NSWindow.ButtonType, Bool)]
    }
    private var chrome: ChromeSnapshot?
    var isTransitioning: Bool { ProcessInfo.processInfo.systemUptime < transitionUntil }

    func attach(_ window: NSWindow) {
        if let old = self.window, old !== window { restoreChrome(old) }
        self.window = window
        if let host = window.delegate as? HostWindow { host.hideChromeInFullscreen = true }
        window.backgroundColor = .black
        refreshFullscreen()
    }

    func detach(_ window: NSWindow) {
        if self.window === window {
            if !window.styleMask.contains(.fullScreen) { restoreChrome(window) }
            chrome = nil
            transitionTarget = nil
            self.window = nil
        }
    }

    private func captureChrome(_ window: NSWindow) {
        guard chrome == nil else { return }
        let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        chrome = ChromeSnapshot(fullSize: window.styleMask.contains(.fullSizeContentView),
            title: window.titleVisibility, transparent: window.titlebarAppearsTransparent,
            toolbarVisible: window.toolbar?.isVisible,
            buttons: types.compactMap { type in
                window.standardWindowButton(type).map { (type, $0.isHidden) }
            })
    }

    private func hideChrome(_ window: NSWindow) {
        captureChrome(window)
        if !window.styleMask.contains(.fullSizeContentView) { window.styleMask.insert(.fullSizeContentView) }
        if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
        if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
        if let toolbar = window.toolbar, toolbar.isVisible { toolbar.isVisible = false }
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            if let control = window.standardWindowButton(button), !control.isHidden { control.isHidden = true }
        }
    }

    private func restoreChrome(_ window: NSWindow) {
        guard let saved = chrome else { return }
        chrome = nil
        if saved.fullSize { window.styleMask.insert(.fullSizeContentView) }
        else { window.styleMask.remove(.fullSizeContentView) }
        window.titleVisibility = saved.title
        window.titlebarAppearsTransparent = saved.transparent
        if let visible = saved.toolbarVisible { window.toolbar?.isVisible = visible }
        for (type, hidden) in saved.buttons { window.standardWindowButton(type)?.isHidden = hidden }
    }

    /// CI-only check of the actual chrome snapshot and restoration, without opening a Space.
    static func verifyChromeRoundTrip() -> Bool {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        defer { w.close() }
        let controller = AnimeWindowState()
        let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let originalButtons = buttons.map { w.standardWindowButton($0)?.isHidden }
        let originalSize = w.styleMask.contains(.fullSizeContentView)
        let originalTitle = w.titleVisibility
        let originalTransparent = w.titlebarAppearsTransparent
        controller.hideChrome(w)
        let hidden = w.styleMask.contains(.fullSizeContentView) &&
            w.titleVisibility == .hidden && w.titlebarAppearsTransparent &&
            buttons.allSatisfy { w.standardWindowButton($0)?.isHidden != false }
        controller.restoreChrome(w)
        return hidden && w.styleMask.contains(.fullSizeContentView) == originalSize &&
            w.titleVisibility == originalTitle &&
            w.titlebarAppearsTransparent == originalTransparent &&
            buttons.map { w.standardWindowButton($0)?.isHidden } == originalButtons
    }

    func activity() {
        lastActivity = ProcessInfo.processInfo.systemUptime
        if !visible { visible = true }
    }

    func hover(_ id: String, _ inside: Bool) {
        if inside {
            hovering.insert(id)
            activity()
        } else {
            hovering.remove(id)
            lastActivity = ProcessInfo.processInfo.systemUptime
        }
    }

    func forget(_ id: String) {
        hovering.remove(id)
        if id == "transport" { scrubbing = false }
    }

    func setScrubbing(_ editing: Bool) {
        scrubbing = editing
        activity()
    }

    func beginTransition(entering: Bool) {
        transitionUntil = ProcessInfo.processInfo.systemUptime + 4
        transitionTarget = entering
        if let window {
            captureChrome(window)
            applyLayout(DesktopPlaybackPolicy.videoOnly(actualFullscreen: window.styleMask.contains(.fullScreen),
                                                       transitionTarget: transitionTarget))
        }
        activity()
    }

    func endTransition() {
        transitionUntil = -10
        transitionTarget = nil
        refreshFullscreen()
        activity()
    }

    private func applyLayout(_ videoOnly: Bool) {
        if fullscreen != videoOnly {
            fullscreen = videoOnly
            hovering.removeAll()
            scrubbing = false
            activity()
        }
    }

    func refreshFullscreen() {
        guard let window else { return }
        if isTransitioning { return }
        transitionTarget = nil
        let actual = window.styleMask.contains(.fullScreen)
        if actual { hideChrome(window) }
        else { restoreChrome(window) }
        applyLayout(actual)
    }

    func toggleFullscreen() {
        guard let window, window.attachedSheet == nil, !isTransitioning else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastToggle >= 0.8 else { return }
        lastToggle = now
        // AppKit's willEnter/willExit notifications own the actual chrome change.
        transitionUntil = now + 4
        activity()
        window.toggleFullScreen(nil)
    }

    func tick(canHide: Bool, delay: Double) {
        refreshFullscreen()
        if !canHide || isTransitioning { activity(); return }
        if visible && DesktopPlaybackPolicy.hideControls(elapsed: ProcessInfo.processInfo.systemUptime - lastActivity,
                                                        canHide: canHide,
                                                        interacting: scrubbing || !hovering.isEmpty, delay: delay) {
            visible = false
        }
    }
}

/// Local AppKit events include the AVKit view and WKWebView without
/// intercepting their clicks, scrolling or keyboard events.
@MainActor
private struct AnimeWindowProbe: NSViewRepresentable {
    let state: AnimeWindowState

    final class Probe: NSView {
        weak var state: AnimeWindowState?
        private weak var tracked: NSWindow?
        private var previousMouseEvents = false
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            cleanup()
            guard let window else { return }
            tracked = window
            previousMouseEvents = window.acceptsMouseMovedEvents
            window.acceptsMouseMovedEvents = true
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window else { return }
                self.state?.attach(window)
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged,
                                                                 .leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
                guard let self, event.window === self.tracked else { return event }
                self.state?.activity()
                return event
            }
        }

        func cleanup() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            if let tracked {
                tracked.acceptsMouseMovedEvents = previousMouseEvents
                state?.detach(tracked)
            }
            tracked = nil
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.state = state
        return view
    }

    func updateNSView(_ view: Probe, context: Context) { view.state = state }
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.cleanup() }
}

struct FullscreenPlayer: NSViewRepresentable {
    let player: AVPlayer?
    var onPiPStart: () -> Void = {}
    var onPiPStop: () -> Void = {}
    var onRestore: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, AVPlayerViewPictureInPictureDelegate {
        var parent: FullscreenPlayer
        init(_ p: FullscreenPlayer) { parent = p }

        func playerViewShouldAutomaticallyDismissAtPicture(inPictureStart playerView: AVPlayerView) -> Bool {
            parent.onPiPStart()
            return true
        }

        func playerViewWillStartPicture(inPicture playerView: AVPlayerView) {
            parent.onPiPStart()
        }

        func playerViewDidStopPicture(inPicture playerView: AVPlayerView) {
            parent.onPiPStop()
        }

        func playerView(_ playerView: AVPlayerView,
                        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
            parent.onRestore()
            completionHandler(true)
        }
    }

    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.player = player
        v.controlsStyle = .floating
        v.allowsPictureInPicturePlayback = true
        v.showsFullScreenToggleButton = true
        v.pictureInPictureDelegate = context.coordinator
        return v
    }

    func updateNSView(_ v: AVPlayerView, context: Context) {
        context.coordinator.parent = self
        if v.player !== player { v.player = player }
    }
}

@MainActor
final class PlayerViewModel: ObservableObject {
    private let ecosystemReaderID = UUID()
    @Published var variants: [PlayableVariant] = []
    @Published var current: PlayableVariant?
    @Published var player: AVPlayer?
    @Published var qualities: [PlayableVariant] = []
    @Published var currentQuality: UUID?
    @Published var showWeb = false
    @Published var isResolving = false
    @Published var note: String?
    @Published var error: String?
    @Published var isLoading = true
    @Published var debug = ""
    @Published var sourceNote = ""
    @Published var playbackError: String?
    @Published var speed = 1.0
    @Published var muted = false
    @Published var volume = 1.0
    @Published private(set) var buffering = false
    private var revision = UUID()
    private var ready = false
    private var wantsPlay = true
    private var resolveTask: Task<Void, Never>?
    /// Сохраняет позицию, когда приложение закрывают через ⌘Q.
    private var quitObs: NSObjectProtocol?
    private var attempts: [(URL, [String: String])] = []
    private var attemptIndex = 0
    private var attemptLog: [String] = []
    private var statusObs: NSKeyValueObservation?
    private var lastQualityTitle: String?
    var onEnd: (() -> Void)?
    var onWatched: (() -> Void)?
    var onNext: (() -> Void)?
    var onPrev: (() -> Void)?
    /// Название для «Сейчас играет» и медиаклавиш.
    var nowTitle = ""
    var nowSubtitle = ""
    /// Нет сети: плеер ждёт её возвращения.
    @Published var offline = false
    private var pathMonitor: NWPathMonitor?
    private var wasPlayingOffline = false
    private var rateKVO: NSKeyValueObservation?
    private var currentAV: (URL, [String: String])?
    private var watchedFired = false
    private var endObserver: NSObjectProtocol?
    var episodeID = 0
    var lastPosition: Double = 0
    private var timeObserver: Any?
    private var observedPlayer: AVPlayer?
    private var stopped = false

    var usesWeb: Bool {
        guard let v = current, v.isWeb else { return false }
        return !v.kodik || showWeb
    }

    func load(episodeID: Int, site: LibSite) async {
        EcosystemSync.shared.enterReader(ecosystemReaderID)
        let prevTitle = current?.title
        savePosition()
        revision = UUID()
        let loadID = revision
        resolveTask?.cancel()
        resetPlayer()
        wantsPlay = true
        isLoading = true; error = nil
        variants = []; current = nil; qualities = []; currentQuality = nil
        showWeb = false; note = nil; debug = ""; sourceNote = ""
        playbackError = nil; isResolving = false
        stopped = false
        watchedFired = false
        self.episodeID = episodeID
        ProgressStore.shared.opened(episodeID)
        ActivityStore.shared.episodeOpened()
        let saved = ProgressStore.shared.get(episodeID)
        lastPosition = Settings.bool("set.resume", true)
            ? DesktopPlaybackPolicy.resume(saved?.position ?? 0, duration: saved?.duration ?? 0) : 0
        if quitObs == nil {
            quitObs = NotificationCenter.default.addObserver(forName: .yumeWillQuit, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.savePosition(); ProgressStore.shared.flush() }
            }
        }
        do {
            let result = try await AnimelibAPI.shared.variantsWithNote(episodeID: episodeID, site: site)
            guard self.revision == loadID, self.episodeID == episodeID, !Task.isCancelled else { return }
            variants = result.variants
            sourceNote = result.note
            isLoading = false
            if let first = variants.first { select(variants.first(where: { $0.title == prevTitle }) ?? first) }
            return
        } catch {
            // устаревшая загрузка (серию уже сменили) ничего не показывает
            guard self.revision == loadID, self.episodeID == episodeID, !Task.isCancelled, !(error is CancellationError) else { return }
            self.error = error.localizedDescription
            let a = await AnimelibAPI.shared.rawText("/episodes/\(episodeID)", site: site)
            guard self.revision == loadID, self.episodeID == episodeID else { return }
            debug = a
        }
        guard self.revision == loadID, self.episodeID == episodeID else { return }
        isLoading = false
    }

    func select(_ v: PlayableVariant) {
        if let player, ready { wantsPlay = player.timeControlStatus != .paused }
        savePosition()
        revision = UUID()
        resolveTask?.cancel()
        resetPlayer()
        note = nil; playbackError = nil; isResolving = false
        showWeb = false; qualities = []; currentQuality = nil
        current = v
        if v.kodik && Settings.bool("set.kodikDirect", true) {
            let token = revision
            isResolving = true
            resolveTask = Task { await playKodik(v, token: token) }
        } else if v.isWeb {
            showWeb = true
        } else if !v.options.isEmpty {
            qualities = v.options
            if let index = DesktopPlaybackPolicy.quality(qualities.map(\.title), preferred: lastQualityTitle) {
                pickQuality(qualities[index])
            }
        } else {
            attempts = AnimePlaybackPolicy.attempts(urls: [v.url], fallbackHeaders: [AnimelibAPI.shared.playbackHeaders])
                .map { ($0.url, $0.headers) }
            attemptIndex = 0; attemptLog = []
            runAttempt()
        }
    }

    private func playKodik(_ v: PlayableVariant, token: UUID) async {
        defer { if token == revision { isResolving = false } }
        do {
            let links = try await Kodik.resolve(v.url)
            guard token == revision, !Task.isCancelled, !stopped else { return }
            qualities = links.map { PlayableVariant(title: "\($0.0)p", url: $0.1, subtitle: nil) }
            if let index = DesktopPlaybackPolicy.quality(qualities.map(\.title), preferred: lastQualityTitle) {
                pickQuality(qualities[index])
            } else {
                note = "Прямой поток недоступен. Используется веб-плеер."
                showWeb = true
            }
        } catch {
            guard token == revision, !Task.isCancelled, !stopped else { return }
            note = "Прямой поток недоступен. Используется веб-плеер."
            showWeb = true
        }
    }

    func pickQuality(_ q: PlayableVariant) {
        if let player, ready { wantsPlay = player.timeControlStatus != .paused }
        savePosition()
        resetPlayer()
        showWeb = false
        currentQuality = q.id
        playbackError = nil
        lastQualityTitle = q.title
        if current?.isWeb == true {
            attempts = AnimePlaybackPolicy.attempts(urls: [q.url], fallbackHeaders: [
                ["Referer": "https://kodikplayer.com/", "Origin": "https://kodikplayer.com", "User-Agent": Kodik.ua]
            ]).map { ($0.url, $0.headers) }
            attemptIndex = 0; attemptLog = []
            runAttempt()
        } else {
            playNative(q)
        }
    }

    /// Родной плеер Animelib: пробуем разные серверы и заголовки, пока видео не откроется.
    private func playNative(_ q: PlayableVariant) {
        let sets: [[String: String]] = [
            AnimelibAPI.shared.playbackHeaders,
            ["Referer": "https://animelib.org/", "Origin": "https://animelib.org"]
        ]
        attempts = AnimePlaybackPolicy.attempts(urls: [q.url] + q.alts, fallbackHeaders: sets)
            .map { ($0.url, $0.headers) }
        attemptIndex = 0
        attemptLog = []
        playbackError = nil
        runAttempt()
    }

    private func runAttempt() {
        guard attemptIndex < attempts.count else { return }
        let (u, h) = attempts[attemptIndex]
        startAV(u, headers: h)
    }

    private func itemStatus(_ item: AVPlayerItem) {
        guard item === player?.currentItem, attemptIndex < attempts.count else { return }
        if item.status == .readyToPlay {
            guard !ready, let p = player else { return }
            playbackError = nil
            let target = DesktopPlaybackPolicy.position(lastPosition, duration: item.duration.seconds) ?? 0
            let finish: @MainActor () -> Void = { [weak self, weak p, weak item] in
                guard let self, let p, let item, p === self.player, item === p.currentItem,
                      item.status == .readyToPlay else { return }
                self.ready = true
                self.buffering = false
                if self.wantsPlay { p.playImmediately(atRate: Float(self.speed)) }
                self.updateNowPlaying()
                self.checkVideo(item)
            }
            if target > 1 {
                p.seek(to: CMTime(seconds: target, preferredTimescale: 600)) { _ in
                    Task { @MainActor in finish() }
                }
            } else { finish() }
            return
        }
        guard item.status == .failed else { return }
        buffering = false
        if offline { return }
        let code = item.errorLog()?.events.last?.errorStatusCode ?? 0
        let msg = item.error?.localizedDescription ?? "неизвестная ошибка"
        let host = attempts[attemptIndex].0.host ?? "?"
        attemptLog.append("\(host): \(code > 0 ? "HTTP \(code)" : msg)")
        attemptIndex += 1
        if attemptIndex < attempts.count {
            runAttempt()
        } else if current?.isWeb == true {
            forceWeb()
            note = "Прямой поток не открылся. Используется веб-плеер."
        } else {
            var seen: [String] = []
            for l in attemptLog where !seen.contains(l) { seen.append(l) }
            playbackError = "Видео не открылось.\n" + seen.joined(separator: "\n")
        }
    }

    /// Звук идёт, а картинки нет (формат не поддерживается): переключаемся на качество ниже.
    private func checkVideo(_ item: AVPlayerItem) {
        Task { @MainActor [weak self, weak item] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, let item, item === self.player?.currentItem,
                  item.status == .readyToPlay, self.player?.timeControlStatus == .playing,
                  item.presentationSize == .zero else { return }
            self.lowerQuality()
        }
    }

    private func lowerQuality() {
        guard let i = qualities.firstIndex(where: { $0.id == currentQuality }),
              let size = Int(qualities[i].title.prefix { $0.isNumber }),
              let next = qualities.filter({ (Int($0.title.prefix { $0.isNumber }) ?? Int.max) < size })
                .max(by: { (Int($0.title.prefix { $0.isNumber }) ?? 0) < (Int($1.title.prefix { $0.isNumber }) ?? 0) }) else {
            playbackError = "Звук есть, но видео не показывается: этот формат не поддерживается устройством. Выбери другое качество или озвучку."
            return
        }
        note = "\(qualities[i].title) не показывает картинку на этом устройстве, включил \(next.title)."
        pickQuality(next)
    }

    func forceWeb() {
        savePosition()
        revision = UUID()
        resolveTask?.cancel()
        isResolving = false
        resetPlayer()
        showWeb = true; note = nil; playbackError = nil
    }

    func webProgress(position: Double, duration: Double, sourceID: UUID, episode: Int) {
        guard !stopped, usesWeb, current?.id == sourceID, episodeID == episode,
              DesktopPlaybackPolicy.webProgress(position, duration: duration) else { return }
        lastPosition = position
        if position > 1 { ProgressStore.shared.update(episode, position: position, duration: duration) }
        markWatched(position)
    }

    func setSpeed(_ value: Double) {
        speed = value
        player?.defaultRate = Float(value)
        if let p = player, p.timeControlStatus != .paused { p.rate = Float(value) }
    }

    func toggleMute() {
        muted = !(player?.isMuted ?? muted)
        player?.isMuted = muted
    }

    func setVolume(_ value: Double) {
        guard value.isFinite else { return }
        volume = min(max(value, 0), 1)
        player?.volume = Float(volume)
    }

    func togglePlayback() {
        guard let p = player else { return }
        if p.timeControlStatus == .paused {
            wantsPlay = true
            if offline { wasPlayingOffline = true }
            if ready { p.playImmediately(atRate: Float(speed)) }
        } else {
            wantsPlay = false
            wasPlayingOffline = false
            p.pause()
        }
        updateNowPlaying()
    }

    func seek(to seconds: Double) {
        guard let p = player, ready,
              let duration = DesktopPlaybackPolicy.timelineDuration(p.currentItem?.duration.seconds ?? 0),
              let target = DesktopPlaybackPolicy.position(seconds, duration: duration) else { return }
        p.seek(to: CMTime(seconds: target, preferredTimescale: 600)) { [weak self, weak p] completed in
            Task { @MainActor in
                guard completed, let self, let p, self.player === p else { return }
                self.savePosition()
                self.updateNowPlaying()
            }
        }
    }

    func retryStream() {
        if let q = qualities.first(where: { $0.id == currentQuality }) { pickQuality(q) }
        else if let current { select(current) }
    }

    private func resetPlayer() {
        if let p = player { volume = Double(p.volume); muted = p.isMuted }
        detachObserver()
        statusObs = nil; rateKVO = nil
        player?.pause(); player = nil
        ready = false; buffering = false
        pathMonitor?.cancel(); pathMonitor = nil
        offline = false; wasPlayingOffline = false; currentAV = nil
        clearNowPlaying()
    }

    private func startAV(_ url: URL, headers: [String: String]) {
        guard !stopped else { return }
        savePosition()
        resetPlayer()
        buffering = true
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let p = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        p.defaultRate = Float(speed); p.isMuted = muted; p.volume = Float(volume)
        player = p
        let id = episodeID
        timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 5, preferredTimescale: 1), queue: .main) { [weak self, weak p] t in
            Task { @MainActor in
                guard let self, let p, p === self.player, id == self.episodeID,
                      self.ready, !self.stopped, t.seconds.isFinite, t.seconds > 1 else { return }
                let dur = p.currentItem?.duration.seconds ?? 0
                self.lastPosition = t.seconds
                ProgressStore.shared.update(id, position: t.seconds, duration: dur)
                self.markWatched(t.seconds)
                self.updateNowPlaying()
            }
        }
        observedPlayer = p
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: p.currentItem, queue: .main) { [weak self, weak p] _ in
            Task { @MainActor in
                guard let self, let p, p === self.player, id == self.episodeID else { return }
                self.finishedPlaying()
            }
        }
        if let other = Self.active, other !== self { other.player?.pause() }
        Self.active = self
        currentAV = (url, headers)
        startNetworkWatch()
        Self.installRemoteCommands()
        rateKVO = p.observe(\.timeControlStatus, options: [.new]) { [weak self, weak p] _, _ in
            Task { @MainActor in
                guard let self, let p, self.player === p else { return }
                self.buffering = !self.ready || p.timeControlStatus == .waitingToPlayAtSpecifiedRate
                self.updateNowPlaying()
            }
        }
        if let item = p.currentItem {
            statusObs = item.observe(\.status, options: [.initial, .new]) { [weak self] it, _ in
                Task { @MainActor in self?.itemStatus(it) }
            }
        }
        updateNowPlaying()
    }

    private static weak var active: PlayerViewModel?

    // MARK: сеть
    private func startNetworkWatch() {
        guard pathMonitor == nil else { return }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self, weak m] path in
            let ok = path.status == .satisfied
            Task { @MainActor in
                guard let self, let m, self.pathMonitor === m else { return }
                self.networkChanged(online: ok)
            }
        }
        m.start(queue: DispatchQueue(label: "yume.player.net"))
        pathMonitor = m
    }

    private func networkChanged(online: Bool) {
        guard !stopped else { return }
        if !online {
            guard !offline else { return }
            offline = true
            wasPlayingOffline = !ready ? wantsPlay : (player?.timeControlStatus ?? .paused) != .paused
            return
        }
        guard offline else { return }
        offline = false
        defer { wasPlayingOffline = false }
        guard wasPlayingOffline else { return }
        if player?.currentItem?.status == .failed, let av = currentAV {
            // за время без сети поток оборвался: открываем заново с того же места
            savePosition()
            wantsPlay = true
            startAV(av.0, headers: av.1)
        } else {
            player?.playImmediately(atRate: Float(speed))
        }
    }

    // MARK: «Сейчас играет» и медиаклавиши
    func updateNowPlaying() {
        guard Self.active === self, let p = player else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: nowTitle.isEmpty ? "Yume" : nowTitle,
            MPMediaItemPropertyArtist: nowSubtitle
        ]
        let d = p.currentItem?.duration.seconds ?? 0
        if d.isFinite, d > 0 { info[MPMediaItemPropertyPlaybackDuration] = d }
        let t = p.currentTime().seconds
        if t.isFinite { info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = t }
        info[MPNowPlayingInfoPropertyPlaybackRate] = Double(p.rate)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = p.timeControlStatus == .paused ? .paused : .playing
    }

    private func clearNowPlaying() {
        guard Self.active === self else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        Self.active = nil
    }

    func skip(_ seconds: Double) {
        guard let p = player else { return }
        let now = p.currentTime().seconds
        guard now.isFinite else { return }
        guard let target = DesktopPlaybackPolicy.position(max(now + seconds, 0), duration: p.currentItem?.duration.seconds ?? 0) else { return }
        p.seek(to: CMTime(seconds: target, preferredTimescale: 600))
    }

    private static var remoteInstalled = false

    private static func installRemoteCommands() {
        guard !remoteInstalled else { return }
        remoteInstalled = true
        let c = MPRemoteCommandCenter.shared()
        func bind(_ cmd: MPRemoteCommand, _ action: @escaping @MainActor (PlayerViewModel) -> Void) {
            cmd.isEnabled = true
            cmd.addTarget { _ in
                Task { @MainActor in
                    if let vm = PlayerViewModel.active { action(vm) }
                }
                return .success
            }
        }
        bind(c.playCommand) { $0.player?.play() }
        bind(c.pauseCommand) { $0.player?.pause() }
        bind(c.togglePlayPauseCommand) { $0.togglePlayback() }
        c.skipForwardCommand.preferredIntervals = [10]
        c.skipBackwardCommand.preferredIntervals = [10]
        bind(c.skipForwardCommand) { $0.skip(10) }
        bind(c.skipBackwardCommand) { $0.skip(-10) }
        bind(c.nextTrackCommand) { $0.onNext?() }
        bind(c.previousTrackCommand) { $0.onPrev?() }
        c.changePlaybackPositionCommand.isEnabled = true
        c.changePlaybackPositionCommand.addTarget { event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let pos = e.positionTime
            Task { @MainActor in
                PlayerViewModel.active?.player?.seek(to: CMTime(seconds: pos, preferredTimescale: 600))
            }
            return .success
        }
    }

    private func finishedPlaying() {
        guard !stopped else { return }
        if let d = player?.currentItem?.duration.seconds, d.isFinite, d > 0 {
            ProgressStore.shared.update(episodeID, position: d, duration: d)
        }
        if Settings.bool("set.autoNext", true) { onEnd?() }
    }

    private func detachObserver() {
        if let o = timeObserver, let p = observedPlayer { p.removeTimeObserver(o) }
        timeObserver = nil; observedPlayer = nil
        if let o = endObserver { NotificationCenter.default.removeObserver(o); endObserver = nil }
    }

    private func savePosition() {
        guard ready, let p = player else { return }
        let pos = p.currentTime().seconds
        let dur = p.currentItem?.duration.seconds ?? 0
        if let position = DesktopPlaybackPolicy.position(pos, duration: dur), episodeID != 0 {
            // Keep a deliberate scrub to zero, without overwriting a resume point on an unopened item.
            let hadPosition = lastPosition > 1
            lastPosition = position
            if position > 1 || hadPosition {
                ProgressStore.shared.update(episodeID, position: position, duration: dur)
            }
        }
    }

    /// Серия считается начатой после 20 секунд просмотра, а не после простого открытия.
    func markWatched(_ pos: Double) {
        guard !watchedFired, pos >= 20 else { return }
        watchedFired = true
        onWatched?()
    }

    func stop() {
        savePosition(); stopped = true; revision = UUID()
        resolveTask?.cancel(); resolveTask = nil
        resetPlayer()
        if let o = quitObs { NotificationCenter.default.removeObserver(o); quitObs = nil }
        onNext = nil; onPrev = nil; onEnd = nil; onWatched = nil
        ProgressStore.shared.flush()
        EcosystemSync.shared.leaveReader(ecosystemReaderID)
    }
}

/// A transport controls layer independent of AVKit's floating controls.
/// Its timeline refreshes only while visible; persistence retains the existing
/// five-second observer and immediate save on a deliberate seek.
@MainActor
private struct AnimeTransportBar: View {
    @ObservedObject var vm: PlayerViewModel
    let player: AVPlayer
    let windowState: AnimeWindowState
    let fullscreen: Bool
    @State private var draft: Double?
    @State private var scrubbing = false

    private func transportButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button {
            windowState.activity()
            action()
        } label: {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    private func speedMenu() -> some View {
        Menu {
            ForEach([0.5, 0.75, 1, 1.25, 1.5, 2], id: \.self) { rate in
                Button {
                    vm.setSpeed(rate)
                    windowState.activity()
                } label: {
                    if vm.speed == rate { Label("\(rate, specifier: "%.2g")×", systemImage: "checkmark") }
                    else { Text("\(rate, specifier: "%.2g")×") }
                }
            }
        } label: {
            Text("\(vm.speed, specifier: "%.2g")×")
                .font(.subheadline.weight(.semibold))
                .frame(minWidth: 42, minHeight: 34)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help("Скорость воспроизведения")
        .accessibilityLabel("Скорость воспроизведения")
    }

    private func timeline(position: Double, duration: Double?) -> some View {
        let maximum = duration ?? 1
        let value = min(max(draft ?? position, 0), maximum)
        return HStack(spacing: 10) {
            Text(DesktopPlaybackPolicy.timeLabel(duration == nil ? position : value))
                .font(.caption.monospacedDigit()).frame(minWidth: 42, alignment: .leading)
            Slider(value: Binding(get: { value }, set: { newValue in
                if scrubbing { draft = newValue }
                else { vm.seek(to: newValue) }
                windowState.activity()
            }), in: 0...maximum) { editing in
                if editing {
                    draft = value
                    scrubbing = true
                } else {
                    if let draft { vm.seek(to: draft) }
                    draft = nil
                    scrubbing = false
                }
                windowState.setScrubbing(editing)
            }
            .tint(Theme.accent)
            .disabled(duration == nil)
            .accessibilityLabel("Позиция видео")
            Text(duration.map { DesktopPlaybackPolicy.timeLabel($0) } ?? "--:--")
                .font(.caption.monospacedDigit()).frame(minWidth: 42, alignment: .trailing)
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let duration = DesktopPlaybackPolicy.timelineDuration(player.currentItem?.duration.seconds ?? 0)
            let position = DesktopPlaybackPolicy.position(player.currentTime().seconds, duration: duration ?? 0) ?? 0
            VStack(spacing: 4) {
                timeline(position: position, duration: duration)
                HStack(spacing: 5) {
                    transportButton("gobackward.10", "Назад на 10 секунд (←)") { vm.skip(-10) }
                    transportButton(player.timeControlStatus == .paused ? "play.fill" : "pause.fill",
                                    player.timeControlStatus == .paused ? "Воспроизвести (Пробел)" : "Пауза (Пробел)") {
                        vm.togglePlayback()
                    }
                    transportButton("goforward.10", "Вперёд на 10 секунд (→)") { vm.skip(10) }
                    Spacer(minLength: 4)
                    transportButton(player.isMuted ? "speaker.slash" : "speaker.wave.2", "Звук (M)") { vm.toggleMute() }
                    Slider(value: Binding(get: { Double(player.volume) }, set: {
                        vm.setVolume($0)
                        windowState.activity()
                    }), in: 0...1) { editing in
                        windowState.setScrubbing(editing)
                    }
                    .tint(.white)
                    .frame(width: 76)
                    .accessibilityLabel("Громкость")
                    speedMenu()
                    transportButton(fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                                    fullscreen ? "Выйти из полноэкранного режима (F / Esc)" : "Полноэкранный режим (F)") {
                        windowState.toggleFullscreen()
                    }
                }
            }
            .padding(.horizontal, 15).padding(.vertical, 9)
            .foregroundStyle(.white)
            .tint(.white)
            .environment(\.colorScheme, .dark)
            .background(Color(red: 0.075, green: 0.075, blue: 0.09).opacity(0.94),
                        in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.14), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
        }
        .frame(maxWidth: 760)
        .onHover { windowState.hover("transport", $0) }
        .onDisappear { windowState.forget("transport") }
    }
}

struct PlayerScreen: View {
    let animeTitle: String
    var anime: Anime? = nil
    let episodes: [EpisodeShort]
    private let networkSite: LibSite
    @State private var current: EpisodeShort
    @State private var inspector = true
    @State private var inspectorTab = "episodes"
    @State private var compactInspector = false
    @State private var retryAttempt = 0
    @AppStorage("anime.player.systemControls") private var systemControls = false
    @AppStorage("anime.player.hideDelay") private var controlsDelay = 3.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var windowState = AnimeWindowState()
    @StateObject private var vm = PlayerViewModel()
    @Environment(\.hostDismiss) private var dismiss

    init(episode: EpisodeShort, animeTitle: String, anime: Anime? = nil, episodes: [EpisodeShort] = []) {
        self.animeTitle = animeTitle
        self.anime = anime
        self.episodes = episodes
        self.networkSite = LibSite.current
        _current = State(initialValue: episode)
    }

    private var index: Int? { episodes.firstIndex(where: { $0.id == current.id }) }
    private var prevEpisode: EpisodeShort? {
        guard let i = index, i > 0 else { return nil }
        return episodes[i - 1]
    }
    private var nextEpisode: EpisodeShort? {
        guard let i = index, i < episodes.count - 1 else { return nil }
        return episodes[i + 1]
    }

    private func seekPlayer(_ seconds: Double) { vm.skip(seconds) }

    private func go(_ ep: EpisodeShort?) {
        guard let ep = ep, ep.id != current.id else { return }
        Haptics.tap()
        windowState.activity()
        vm.stop()
        current = ep
    }

    private func pill(_ text: String) -> some View {
        HStack(spacing: 6) {
            Text(text).font(.subheadline.weight(.medium)).lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
    }

    private func arrow(_ name: String, _ ep: EpisodeShort?) -> some View {
        Button { go(ep) } label: {
            Image(systemName: name)
                .font(.headline)
                .frame(width: 42, height: 40)
                .background(.ultraThinMaterial, in: Circle())
        }
        .buttonStyle(.pressable)
        .disabled(ep == nil)
        .opacity(ep == nil ? 0.35 : 1)
    }

    private var sourceNames: [String] {
        var out: [String] = []
        for v in vm.variants {
            let n = v.player.isEmpty ? "Другие" : v.player
            if !out.contains(n) { out.append(n) }
        }
        return out
    }

    private var sourcePicker: some View {
        Menu {
            ForEach(sourceNames, id: \.self) { n in
                Section(n) {
                    ForEach(vm.variants.filter { ($0.player.isEmpty ? "Другие" : $0.player) == n }) { v in
                        Button {
                            vm.select(v)
                            windowState.activity()
                        } label: {
                            if v.id == vm.current?.id { Label(v.title, systemImage: "checkmark") }
                            else { Text(v.title) }
                        }
                    }
                }
            }
            if let v = vm.current, v.isWeb {
                Divider()
                if v.kodik && !vm.showWeb {
                    Button { vm.forceWeb(); windowState.activity() } label: {
                        Label("Веб-плеер вместо прямого", systemImage: "globe")
                    }
                }
                Link(destination: v.url) { Label("Открыть в Safari", systemImage: "safari") }
            }
        } label: {
            pill(vm.current?.title ?? (vm.isLoading ? "Загрузка…" : "Озвучка"))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .disabled(vm.variants.isEmpty)
        .help("Выбрать озвучку и источник")
    }

    @ViewBuilder
    private var qualityPicker: some View {
        if vm.qualities.count > 1 {
            Menu {
                ForEach(vm.qualities) { q in
                    Button { vm.pickQuality(q); windowState.activity() } label: {
                        if q.id == vm.currentQuality { Label(q.title, systemImage: "checkmark") }
                        else { Text(q.title) }
                    }
                }
            } label: {
                pill(vm.qualities.first(where: { $0.id == vm.currentQuality })?.title ?? "Качество")
                    .frame(maxWidth: 110)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .help("Качество видео")
        }
    }

    private var controls: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                arrow("chevron.left", prevEpisode)
                sourcePicker
                qualityPicker
                arrow("chevron.right", nextEpisode)
            }
        if let n = vm.note, !n.isEmpty {
            Text(n)
                .font(.caption2)
                .foregroundStyle(.orange)
                .multilineTextAlignment(.leading)
                .lineLimit(2)
                .help(n)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        if !vm.sourceNote.isEmpty, Keychain.get("lib.token") == nil {
            Button {
                AppRouter.shared.tab = 3
                if let w = NSApp.windows.first(where: { !($0.delegate is HostWindow) && $0.isVisible && $0.canBecomeMain }) {
                    w.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                }
            } label: {
                Label("Войти в аккаунт, чтобы открылся плеер Animelib", systemImage: "person.crop.circle.badge.checkmark")
                    .font(.footnote.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if !vm.sourceNote.isEmpty {
            Text(vm.sourceNote)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .lineLimit(2)
                .help(vm.sourceNote)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var playerOptions: some View {
        Menu {
            Toggle("Системные элементы AVKit (PiP / AirPlay)", isOn: $systemControls)
                .disabled(vm.usesWeb)
            Button("Показать управление (H)") { windowState.activity() }
        } label: {
            Image(systemName: "gearshape").frame(width: 30, height: 30)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help("Настройки плеера")
        .accessibilityLabel("Настройки плеера")
    }

    private var fullscreenButton: some View {
        Button { windowState.toggleFullscreen() } label: {
            Image(systemName: windowState.fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.headline)
                .frame(width: 36, height: 34)
        }
        .buttonStyle(.plain)
        .help(windowState.fullscreen ? "Выйти из полного экрана (F / Esc)" : "Полноэкранный режим (F)")
        .accessibilityLabel(windowState.fullscreen ? "Выйти из полного экрана" : "На весь экран")
    }

    private func mediaBar(wide: Bool) -> some View {
        HStack(spacing: 12) {
            Button("Закрыть") { vm.stop(); dismiss() }
                .buttonStyle(.bordered)
            if vm.usesWeb {
                Text("Веб-плеер").font(.caption).foregroundStyle(.secondary)
            } else if vm.buffering {
                Text("Буферизация…").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button {
                if wide { inspector.toggle() }
                else { compactInspector = true }
            } label: { Image(systemName: "sidebar.right") }
                .buttonStyle(.bordered)
                .help("Серии и комментарии")
                .accessibilityLabel("Серии и комментарии")
            playerOptions
            fullscreenButton
        }
        .padding(.horizontal, 14).padding(.bottom, 6)
    }

    private var fullscreenTools: some View {
        HStack(spacing: 6) {
            Menu {
                Button("Предыдущая серия") { go(prevEpisode) }.disabled(prevEpisode == nil)
                Button("Следующая серия") { go(nextEpisode) }.disabled(nextEpisode == nil)
                Divider()
                ForEach(vm.variants) { variant in
                    Button { vm.select(variant); windowState.activity() } label: {
                        if variant.id == vm.current?.id { Label(variant.title, systemImage: "checkmark") }
                        else { Text(variant.title) }
                    }
                }
                if vm.qualities.count > 1 {
                    Divider()
                    ForEach(vm.qualities) { quality in
                        Button { vm.pickQuality(quality); windowState.activity() } label: {
                            if quality.id == vm.currentQuality { Label(quality.title, systemImage: "checkmark") }
                            else { Text(quality.title) }
                        }
                    }
                }
            } label: {
                Image(systemName: "list.bullet").frame(width: 34, height: 34)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .help("Серии, озвучка и качество")
            Button { compactInspector = true; windowState.activity() } label: {
                Image(systemName: "sidebar.right").frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .help("Серии и комментарии")
            .accessibilityLabel("Серии и комментарии")
            playerOptions
            fullscreenButton
        }
        .padding(6)
        .foregroundStyle(.white)
        .tint(.white)
        .environment(\.colorScheme, .dark)
        .background(.black.opacity(0.82), in: Capsule())
        .onHover { windowState.hover("header", $0) }
        .onDisappear { windowState.forget("header") }
    }

    private var inspectorContent: some View {
        VStack(spacing: 8) {
            Picker("Панель", selection: $inspectorTab) {
                Text("Серии").tag("episodes")
                Text("Комментарии").tag("comments")
            }.pickerStyle(.segmented).padding(10)
            ScrollView {
                if inspectorTab == "episodes" {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(episodes) { ep in
                            Button { if ep.id != current.id { go(ep) } } label: {
                                HStack {
                                    Text(ep.title).lineLimit(2)
                                    Spacer()
                                    if ep.id == current.id { Image(systemName: "play.fill").foregroundStyle(Theme.accent) }
                                    else if ProgressStore.shared.get(ep.id)?.finished == true {
                                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary)
                                    }
                                }.padding(9).frame(maxWidth: .infinity, alignment: .leading)
                                .background(ep.id == current.id ? Theme.accent.opacity(0.13) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 9))
                            }.buttonStyle(.plain)
                        }
                    }.padding(.horizontal, 10)
                } else {
                    CommentsSection(postID: current.id, postType: "episode", site: networkSite)
                        .id(current.id).padding(.horizontal, 12)
                }
            }
        }
    }

    private var canHideControls: Bool {
        guard !compactInspector, !vm.isLoading, !vm.isResolving, vm.error == nil,
              vm.playbackError == nil, !vm.offline else { return false }
        if vm.usesWeb { return true }  // Web providers own their transport controls.
        guard let p = vm.player else { return false }
        return !vm.buffering && p.timeControlStatus == .playing
    }

    private var videoSurface: some View {
        ZStack {
            Color.black
            if vm.usesWeb, let v = vm.current {
                let episode = current.id
                WebPlayerView(url: v.url, onProgress: { pos, dur in
                    vm.webProgress(position: pos, duration: dur, sourceID: v.id, episode: episode)
                })
                .id("\(episode)-\(v.id)")
                .aspectRatio(16/9, contentMode: .fit)
            } else if let p = vm.player {
                DesktopAVPlayer(player: p, systemControls: systemControls)
                if !systemControls {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture(count: 2) { windowState.toggleFullscreen() }
                        .accessibilityHidden(true)
                }
            } else if vm.isLoading || vm.isResolving {
                VStack(spacing: 12) {
                    ProgressView().tint(.white)
                    Text(vm.isResolving ? "Подключение к источнику…" : "Загрузка серии…")
                        .font(.subheadline).foregroundStyle(.white)
                }
            } else if let e = vm.error {
                failurePanel(e) { retryAttempt += 1 }
            } else {
                failurePanel("Нет доступных источников видео.") { retryAttempt += 1 }
            }

            if let error = vm.playbackError, !vm.usesWeb {
                failurePanel(error) { vm.retryStream(); windowState.activity() }
            } else if vm.offline {
                VStack {
                    Spacer()
                    Label("Нет сети. Ожидание подключения…", systemImage: "wifi.slash")
                        .font(.caption.weight(.medium)).foregroundStyle(.white)
                        .padding(10).background(.black.opacity(0.85), in: Capsule())
                        .padding(.bottom, windowState.visible ? 106 : 18)
                }.allowsHitTesting(false)
            } else if vm.buffering, vm.player != nil, !vm.usesWeb {
                ProgressView().tint(.white)
                    .padding(14).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            if windowState.fullscreen && windowState.visible {
                fullscreenTools.padding(.horizontal, 16).padding(.top, 12)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            if windowState.visible, !systemControls, !vm.usesWeb, let p = vm.player {
                AnimeTransportBar(vm: vm, player: p, windowState: windowState, fullscreen: windowState.fullscreen)
                    .id(ObjectIdentifier(p))
                    .padding(.horizontal, 14).padding(.bottom, 12)
                    .transition(.opacity)
            }
        }
        .clipped()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: windowState.visible)
    }

    private func failurePanel(_ message: String, retry: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.circle").font(.title2)
            Text(message).font(.footnote).multilineTextAlignment(.center)
                .textSelection(.enabled).lineLimit(6)
            HStack {
                Button("Повторить") { retry() }
                Button(windowState.fullscreen ? "Выйти из полного экрана" : "Полный экран") { windowState.toggleFullscreen() }
                Button("Закрыть") { vm.stop(); dismiss() }
            }.buttonStyle(.bordered)
        }
        .foregroundStyle(.white).tint(.white)
        .environment(\.colorScheme, .dark)
        .padding(20)
        .frame(maxWidth: 470)
        .background(.black.opacity(0.93), in: RoundedRectangle(cornerRadius: 16))
    }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        // Same video in both modes. No NavigationStack/toolbar
                        // reserves titlebar space above the fullscreen surface.
                        videoSurface
                        if !windowState.fullscreen {
                            controls
                            mediaBar(wide: geo.size.width >= 900)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if !windowState.fullscreen && inspector && geo.size.width >= 900 {
                        Divider()
                        inspectorContent.frame(width: 300)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(windowState.fullscreen ? Color.black : Theme.card)
        .ignoresSafeArea(.container, edges: windowState.fullscreen ? .all : [])
        .background(AnimeWindowProbe(state: windowState).frame(width: 0, height: 0))
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { note in
            if let window = note.object as? NSWindow, window === windowState.window { windowState.beginTransition(entering: true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { note in
            if let window = note.object as? NSWindow, window === windowState.window { windowState.beginTransition(entering: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            if let window = note.object as? NSWindow, window === windowState.window { windowState.endTransition() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            if let window = note.object as? NSWindow, window === windowState.window { windowState.endTransition() }
        }
        .task {
            while !Task.isCancelled {
                windowState.tick(canHide: canHideControls, delay: controlsDelay)
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        .macSheet(isPresented: $compactInspector, title: "Серии и комментарии") { inspectorContent }
        .task(id: "\(current.id)-\(retryAttempt)") {
            let ep = current
            vm.onWatched = { if let a = anime { HistoryStore.forSite(networkSite).record(anime: a, episode: ep) } }
            vm.onEnd = { go(nextEpisode) }
            vm.onNext = { go(nextEpisode) }
            vm.onPrev = { go(prevEpisode) }
            vm.nowTitle = animeTitle
            vm.nowSubtitle = ep.title
            await vm.load(episodeID: ep.id, site: networkSite)
        }
        .background {
            ZStack {
                KeyShortcut(.space) { windowState.activity(); vm.togglePlayback() }
                KeyShortcut(.leftArrow) { windowState.activity(); seekPlayer(-10) }
                KeyShortcut(.rightArrow) { windowState.activity(); seekPlayer(10) }
                KeyShortcut(.upArrow) {
                    if let p = vm.player { windowState.activity(); vm.setVolume(Double(p.volume) + 0.05) }
                }
                KeyShortcut(.downArrow) {
                    if let p = vm.player { windowState.activity(); vm.setVolume(Double(p.volume) - 0.05) }
                }
            }
            .disabled(vm.usesWeb || vm.player == nil || compactInspector)
            KeyCodeShortcut(keyCode: 3, enabled: !compactInspector) { windowState.toggleFullscreen() }
                .frame(width: 0, height: 0)
            KeyCodeShortcut(keyCode: 4, enabled: !compactInspector) { windowState.activity() }
                .frame(width: 0, height: 0)
            KeyCodeShortcut(keyCode: 46, enabled: !vm.usesWeb && vm.player != nil && !compactInspector) { windowState.activity(); vm.toggleMute() }
                .frame(width: 0, height: 0)
            ZStack {
                KeyShortcut(.leftArrow, .command) { go(prevEpisode) }
                KeyShortcut(.rightArrow, .command) { go(nextEpisode) }
                KeyShortcut(.escape) {
                    windowState.refreshFullscreen()
                    if windowState.isTransitioning { windowState.activity(); return }
                    if windowState.fullscreen { windowState.toggleFullscreen() }
                    else { vm.stop(); dismiss() }
                }
            }.disabled(compactInspector)
        }
        .windowTitle("\(animeTitle) · \(current.title)")
        .onDisappear { vm.stop() }
    }
}

#if os(macOS)
@MainActor func verifyDesktopPlayerChrome() -> Bool { AnimeWindowState.verifyChromeRoundTrip() }
#endif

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
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.allowsPictureInPicturePlayback = true
        view.showsFullScreenToggleButton = false
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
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

    func openFullscreen() { MacFullscreen.toggle() }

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
        muted.toggle()
        player?.isMuted = muted
    }

    private func resetPlayer() {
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
        p.defaultRate = Float(speed); p.isMuted = muted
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
        bind(c.togglePlayPauseCommand) { vm in
            guard let p = vm.player else { return }
            if p.timeControlStatus == .paused { p.play() } else { p.pause() }
        }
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
        guard let ep = ep else { return }
        Haptics.tap()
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

    private var controls: some View {
        VStack(spacing: 4) {
        HStack(spacing: 8) {
            arrow("chevron.left", prevEpisode)
            Menu {
                ForEach(sourceNames, id: \.self) { n in
                    Section(n) {
                        ForEach(vm.variants.filter { ($0.player.isEmpty ? "Другие" : $0.player) == n }) { v in
                            Button { vm.select(v) } label: {
                                if v.id == vm.current?.id { Label(v.title, systemImage: "checkmark") }
                                else { Text(v.title) }
                            }
                        }
                    }
                }
                if let v = vm.current, v.isWeb {
                    Divider()
                    if v.kodik && !vm.showWeb {
                        Button { vm.forceWeb() } label: { Label("Веб-плеер вместо прямого", systemImage: "globe") }
                    }
                    Link(destination: v.url) { Label("Открыть в Safari", systemImage: "safari") }
                }
            } label: {
                pill(vm.current?.title ?? (vm.isLoading ? "Загрузка…" : "Озвучка"))
            }
            .disabled(vm.variants.isEmpty)
            if vm.qualities.count > 1 {
                Menu {
                    ForEach(vm.qualities) { q in
                        Button { vm.pickQuality(q) } label: {
                            if q.id == vm.currentQuality { Label(q.title, systemImage: "checkmark") }
                            else { Text(q.title) }
                        }
                    }
                } label: {
                    pill(vm.qualities.first(where: { $0.id == vm.currentQuality })?.title ?? "Качество")
                        .frame(maxWidth: 110)
                }
            }
            arrow("chevron.right", nextEpisode)
        }
        if let n = vm.note, !n.isEmpty {
            Text(n)
                .font(.caption2)
                .foregroundStyle(.orange)
                .multilineTextAlignment(.leading)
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
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var mediaBar: some View {
        HStack(spacing: 12) {
            if !vm.usesWeb, vm.player != nil {
                Button { vm.skip(-10) } label: { Image(systemName: "gobackward.10") }
                    .help("Назад на 10 секунд (←)")
                Button { vm.skip(10) } label: { Image(systemName: "goforward.10") }
                    .help("Вперёд на 10 секунд (→)")
                Menu {
                    ForEach([0.5, 0.75, 1, 1.25, 1.5, 2], id: \.self) { rate in
                        Button { vm.setSpeed(rate) } label: {
                            if vm.speed == rate { Label("\(rate, specifier: "%.2g")×", systemImage: "checkmark") }
                            else { Text("\(rate, specifier: "%.2g")×") }
                        }
                    }
                } label: { Text("\(vm.speed, specifier: "%.2g")×") }
                    .help("Скорость воспроизведения")
                Button { vm.toggleMute() } label: {
                    Image(systemName: vm.muted ? "speaker.slash" : "speaker.wave.2")
                }.help("Выключить или включить звук (M)")
                Text(vm.buffering ? "Буферизация…" : "AVKit")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button { vm.openFullscreen() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .help("Полноэкранный режим (F)")
                // Keep system volume and time scrubber inside AVPlayerView.
            } else {
                if vm.usesWeb { Text("Управление в веб-плеере").font(.caption).foregroundStyle(.secondary) }
                Spacer()
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 18).padding(.bottom, 8)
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

    private var videoSurface: some View {
        ZStack {
            Color.black
            if vm.usesWeb, let v = vm.current {
                let episode = current.id
                WebPlayerView(url: v.url, onProgress: { pos, dur in
                    vm.webProgress(position: pos, duration: dur, sourceID: v.id, episode: episode)
                }).id("\(episode)-\(v.id)")
            } else if let p = vm.player {
                DesktopAVPlayer(player: p)
            } else if vm.isLoading || vm.isResolving {
                ProgressView().tint(.white)
            } else if let e = vm.error {
                VStack(spacing: 16) {
                    Text(e).foregroundStyle(.white).textSelection(.enabled)
                    Button("Повторить") { Task { await vm.load(episodeID: current.id, site: networkSite) } }
                }.padding()
            }
        }
        .overlay(alignment: .top) {
            if vm.offline {
                Label("Нет сети. Ожидание подключения…", systemImage: "wifi.slash")
                    .font(.caption.weight(.medium)).foregroundStyle(.white)
                    .padding(10).background(.black.opacity(0.75), in: Capsule()).padding(10)
            }
        }
        .overlay(alignment: .bottom) {
            if let error = vm.playbackError, !vm.usesWeb {
                Text(error).font(.caption).foregroundStyle(.white).padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.black.opacity(0.75)).textSelection(.enabled)
            }
        }
        .aspectRatio(16/9, contentMode: .fit)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        videoSurface
                        controls
                        mediaBar
                        Spacer(minLength: 0)
                    }.frame(maxWidth: .infinity)
                    if inspector && geo.size.width >= 900 {
                        Divider()
                        inspectorContent.frame(width: 300)
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Закрыть") { vm.stop(); dismiss() }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            if geo.size.width >= 900 { inspector.toggle() }
                            else { compactInspector = true }
                        } label: { Image(systemName: "sidebar.right") }
                        .help("Серии и комментарии")
                    }
                }
            }
            .background(AppBackground())
            .navigationTitle(current.title)
            .navigationBarTitleDisplayMode(.inline)
        }
        .macSheet(isPresented: $compactInspector, title: "Серии и комментарии") { inspectorContent }
        .task(id: current.id) {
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
                KeyShortcut(.space) {
                    if let p = vm.player {
                        if p.timeControlStatus == .paused { p.playImmediately(atRate: Float(vm.speed)) } else { p.pause() }
                    }
                }
                KeyShortcut(.leftArrow) { seekPlayer(-10) }
                KeyShortcut(.rightArrow) { seekPlayer(10) }
            }
            .disabled(vm.usesWeb || vm.player == nil || compactInspector)
            KeyCodeShortcut(keyCode: 3, enabled: !compactInspector) { vm.openFullscreen() }
                .frame(width: 0, height: 0)
            KeyCodeShortcut(keyCode: 46, enabled: !vm.usesWeb && vm.player != nil && !compactInspector) { vm.toggleMute() }
                .frame(width: 0, height: 0)
            ZStack {
                KeyShortcut(.leftArrow, .command) { go(prevEpisode) }
                KeyShortcut(.rightArrow, .command) { go(nextEpisode) }
                KeyShortcut(.escape) { if !MacFullscreen.isOn { vm.stop(); dismiss() } else { vm.openFullscreen() } }
            }.disabled(compactInspector)
        }
        .windowTitle("\(animeTitle) · \(current.title)")
        .onDisappear { vm.stop() }
    }
}

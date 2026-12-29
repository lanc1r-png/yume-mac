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

// MARK: - Ранобэ: офлайн-хранилище
struct SavedChapter: Codable {
    let id: Int
    let volume: String
    let number: String
    let name: String
    var date: Date? = nil
}

struct OfflineEntry: Codable {
    var novel: Anime
    var chapters: [SavedChapter]
    var files: [Int: Int]
    var updated: Date
    var sourceSite: String? = nil
}

/// Размер по-русски: «0 КБ», «820 КБ», «107,7 МБ», «1,25 ГБ» (системный формат давал «Zero KB»).
func fmtBytes(_ n: Int) -> String {
    func num(_ v: Double, _ digits: Int) -> String {
        String(format: "%.\(digits)f", v).replacingOccurrences(of: ".", with: ",")
    }
    if n <= 0 { return "0 КБ" }
    let kb = Double(n) / 1000
    if kb < 1000 { return "\(max(1, Int(kb.rounded()))) КБ" }
    let mb = kb / 1000
    if mb < 1000 { return num(mb, mb < 100 ? 1 : 0) + " МБ" }
    return num(mb / 1000, 2) + " ГБ"
}

let ruDateFmt: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "ru_RU")
    f.dateFormat = "d MMMM, HH:mm"
    return f
}()
/// «21 ноября, 23:51»
func ruDate(_ d: Date) -> String { ruDateFmt.string(from: d) }

/// Скачанные главы лежат в Application Support/Offline/<id тайтла>/:
/// <id главы>.json (ответ сайта как есть) и картинки <id главы>_<хэш>.img.
@MainActor
final class OfflineStore: ObservableObject {
    static let shared = OfflineStore()
    static let manga = OfflineStore(folder: "OfflineManga")
    static var current: OfflineStore { LibSite.current.isManga ? manga : shared }
    @Published private(set) var entries: [Int: OfflineEntry] = [:]
    nonisolated let root: URL
    private var manifestUnreadable = false

    init(folder: String = "Offline") {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var dir = base.appendingPathComponent(folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? dir.setResourceValues(rv)
        root = dir
        let manifest = dir.appendingPathComponent("manifest.json")
        if FileManager.default.fileExists(atPath: manifest.path) {
            if let d = try? Data(contentsOf: manifest),
               let v = try? JSONDecoder().decode([Int: OfflineEntry].self, from: d) {
                entries = v
            } else {
                // Never overwrite an unreadable legacy manifest with an empty one.
                manifestUnreadable = true
            }
        }
    }

    nonisolated func folder(_ novel: Int) -> URL { root.appendingPathComponent(String(novel), isDirectory: true) }
    nonisolated func chapterFile(_ novel: Int, _ chapter: Int) -> URL { folder(novel).appendingPathComponent("\(chapter).json") }
    nonisolated func mangaPageFile(_ novel: Int, _ chapter: Int, _ index: Int) -> URL {
        folder(novel).appendingPathComponent("\(chapter)_\(index).img")
    }
    nonisolated func coverFile(_ novel: Int) -> URL { folder(novel).appendingPathComponent("cover.img") }
    nonisolated func imageFile(novel: Int, chapter: Int, url: URL) -> URL {
        var h: UInt64 = 5381
        for b in url.absoluteString.utf8 { h = (h &* 33) &+ UInt64(b) }
        return folder(novel).appendingPathComponent("\(chapter)_\(String(h, radix: 36)).img")
    }

    private func persist() {
        guard !manifestUnreadable else { return }
        if let d = try? JSONEncoder().encode(entries) {
            try? OfflineFilePolicy.writeNonEmpty(d, to: root.appendingPathComponent("manifest.json"))
        }
    }

    static var usedBytes: Int { shared.totalBytes + manga.totalBytes }
    static var limitBytes: Int { UserDefaults.standard.integer(forKey: "off.limitGB") * 1_000_000_000 }
    static var purgeMode: Bool { UserDefaults.standard.string(forKey: "off.overflow") == "purge" }

    var avgChapterBytes: Int? {
        let n = entries.values.reduce(0) { $0 + $1.files.count }
        return n > 0 ? totalBytes / n : nil
    }

    var allEntries: [OfflineEntry] { entries.values.sorted { $0.updated > $1.updated } }
    var totalBytes: Int { entries.values.reduce(0) { $0 + $1.files.values.reduce(0, +) } }
    func isDownloaded(_ novel: Int, _ chapter: Int) -> Bool {
        entries[novel]?.files[chapter] != nil &&
            OfflineFilePolicy.nonEmptyFileSize(chapterFile(novel, chapter)) != nil
    }
    func isDownloaded(_ anime: Anime, _ chapter: Int, site: LibSite) -> Bool {
        accepts(anime, site: site) && isDownloaded(anime.id, chapter)
    }
    func downloadedCount(_ novel: Int) -> Int {
        entries[novel]?.files.keys.filter { isDownloaded(novel, $0) }.count ?? 0
    }

    func coverURL(_ novel: Int) -> URL? {
        let f = coverFile(novel)
        return FileManager.default.fileExists(atPath: f.path) ? f : nil
    }

    /// Список глав, сохранённый вместе с тайтлом, только скачанные.
    func savedChapters(_ novel: Int) -> [NovelChapter] {
        guard let e = entries[novel] else { return [] }
        return e.chapters
            .filter { isDownloaded(novel, $0.id) }
            .map { NovelChapter(id: $0.id, volume: $0.volume, number: $0.number, name: $0.name, date: $0.date) }
    }

    private struct FolderOwner: Codable, Equatable { let site: String; let slug: String }
    private func ownerURL(_ novel: Int) -> URL { folder(novel).appendingPathComponent(".source-v1.json") }

    /// Keep existing physical folders. Never infer ownership of an unindexed partial
    /// directory or let two source namespaces overwrite it.
    func accepts(_ anime: Anime, site: LibSite) -> Bool {
        guard !manifestUnreadable, site.isBook, (site.isManga == (self === Self.manga)), anime.id > 0,
              let slug = anime.slugUrl, !slug.isEmpty else { return false }
        let marker = ownerURL(anime.id)
        let hasMarker = FileManager.default.fileExists(atPath: marker.path)
        if hasMarker {
            guard let raw = try? Data(contentsOf: marker),
                  let owner = try? JSONDecoder().decode(FolderOwner.self, from: raw),
                  owner == FolderOwner(site: site.key, slug: slug) else { return false }
        }
        if let entry = entries[anime.id] {
            guard entry.novel.slugUrl == slug else { return false }
            if let source = entry.sourceSite { return source == site.key }
            if hasMarker || !site.isManga { return true }
            if let ids = entry.novel.siteIDs {
                guard let ownID = Int(site.id), ids.contains(ownID) else { return false }
                let other = site.isHentai ? LibSite.manga : LibSite.hentai
                if let otherID = Int(other.id), ids.contains(otherID) { return false }
                return true
            }
            return !site.isHentai // legacy default
        }
        if hasMarker { return true }
        let dir = folder(anime.id)
        if FileManager.default.fileExists(atPath: dir.path) {
            guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path), files.isEmpty else { return false }
        }
        return !manifestUnreadable
    }

    func claim(_ anime: Anime, site: LibSite) throws {
        guard !manifestUnreadable, accepts(anime, site: site), let slug = anime.slugUrl else {
            throw NSError(domain: "offline", code: 6, userInfo: [NSLocalizedDescriptionKey: "Конфликт источника или повреждённый манифест. Старые файлы не изменены."])
        }
        let target = ownerURL(anime.id)
        if !FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.createDirectory(at: folder(anime.id), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(FolderOwner(site: site.key, slug: slug))
            try OfflineFilePolicy.writeNonEmpty(data, to: target)
        }
    }

    /// Обновляем сохранённый список глав, пока есть сеть (чтобы офлайн было что показать).
    func refresh(novel: Anime, chapters: [NovelChapter], site: LibSite = .current) {
        guard accepts(novel, site: site), var e = entries[novel.id] else { return }
        e.novel = novel
        e.chapters = chapters.map { $0.saved }
        entries[novel.id] = e
        persist()
    }

    func record(novel: Anime, chapters: [NovelChapter], chapter: NovelChapter, raw: Data, extraBytes: Int, site: LibSite) throws {
        try claim(novel, site: site)
        guard !manifestUnreadable else {
            throw NSError(domain: "offline", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Манифест скачанных глав не читается. Старые файлы сохранены; восстановите манифест перед загрузкой."
            ])
        }
        var e = entries[novel.id] ?? OfflineEntry(novel: novel, chapters: [], files: [:], updated: Date())
        e.novel = novel
        e.sourceSite = site.key
        if !chapters.isEmpty { e.chapters = chapters.map { $0.saved } }
        e.files[chapter.id] = raw.count + extraBytes
        e.updated = Date()
        var updated = entries
        updated[novel.id] = e
        try OfflineFilePolicy.commitChapter(raw, to: chapterFile(novel.id, chapter.id),
                                            manifest: updated, at: root.appendingPathComponent("manifest.json"))
        entries = updated
    }

    func remove(novel: Int, chapter: Int) {
        guard !DownloadManager.shared.isWriting(novel: novel, store: self),
              let existing = entries[novel], accepts(existing.novel, site: .current), var e = entries[novel] else { return }
        try? FileManager.default.removeItem(at: chapterFile(novel, chapter))
        let prefix = "\(chapter)_"
        if let names = try? FileManager.default.contentsOfDirectory(atPath: folder(novel).path) {
            for n in names where n.hasPrefix(prefix) {
                try? FileManager.default.removeItem(at: folder(novel).appendingPathComponent(n))
            }
        }
        e.files[chapter] = nil
        if e.files.isEmpty {
            remove(novel: novel)
        } else {
            entries[novel] = e
            persist()
        }
    }

    func remove(novel: Int) {
        guard !DownloadManager.shared.isWriting(novel: novel, store: self),
              let entry = entries[novel], accepts(entry.novel, site: .current) else { return }
        try? FileManager.default.removeItem(at: folder(novel))
        entries[novel] = nil
        persist()
    }

    func removeAll() {
        for entry in allEntries where accepts(entry.novel, site: .current) {
            remove(novel: entry.novel.id)
        }
    }

    /// Глава с телефона: картинки подменяются локальными файлами.
    func blocks(novel: Int, chapter: Int) -> [ReaderBlock]? {
        guard isDownloaded(novel, chapter),
              let data = try? Data(contentsOf: chapterFile(novel, chapter)),
              let root = J.obj(data) as? [String: Any],
              let d = root["data"] as? [String: Any] else { return nil }
        let att = (d["attachments"] as? [[String: Any]]) ?? []
        let parsed = ReaderParser.parse(d["content"], attachments: att)
        if parsed.isEmpty { return nil }
        return parsed.map { (b: ReaderBlock) -> ReaderBlock in
            if case .image(let i, let u) = b {
                let f = imageFile(novel: novel, chapter: chapter, url: u)
                if FileManager.default.fileExists(atPath: f.path) { return .image(i, f) }
            }
            return b
        }
    }
}

// MARK: - Ранобэ: очередь загрузок
final class BackgroundBox {
    var id = UIBackgroundTaskIdentifier.invalid
}

@MainActor
final class DownloadProgress: ObservableObject {
    @Published var status = ""
}

@MainActor
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()

    struct Job: Codable {
        let novel: Anime
        var savedChapters: [SavedChapter]
        let savedChapter: SavedChapter
        let siteKey: String
        let owner: Int?
        var state: OfflineWorkState = .queued
        var error: String? = nil
        var id: OfflineWorkKey { .init(site: siteKey, title: novel.id, chapter: savedChapter.id) }
        var catalogKey: String { "\(siteKey):\(novel.id)" }
        var site: LibSite { siteKey == "hentai" ? .hentai : (siteKey == "manga" ? .manga : .ranobe) }
        @MainActor var store: OfflineStore { site.isManga ? .manga : .shared }
        var chapter: NovelChapter {
            NovelChapter(id: savedChapter.id, volume: savedChapter.volume, number: savedChapter.number,
                         name: savedChapter.name, date: savedChapter.date)
        }
        var chapters: [NovelChapter] {
            savedChapters.map { NovelChapter(id: $0.id, volume: $0.volume, number: $0.number, name: $0.name, date: $0.date) }
        }
    }

    private struct Snapshot: Codable {
        var jobs: [Job]
        var catalogs: [String: [SavedChapter]]
        var paused: Bool
    }
    @Published private(set) var jobs: [Job] = []
    @Published private(set) var paused = false
    @Published private(set) var current: OfflineWorkKey?
    @Published private(set) var notice: String?
    @Published private(set) var queueBlocked = false
    let progress = DownloadProgress()
    var status: String { get { progress.status } set { progress.status = newValue } }
    private var worker: Task<Void, Never>?
    private var monitor = NWPathMonitor()
    private var accountObserver: AnyCancellable?
    private var profileObserver: AnyCancellable?
    @Published private var networkReady = false
    @Published private(set) var expensive = false
    private let file: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("YumeDownloadQueue-v1.json")
    private let maxBytes = 32 * 1024 * 1024

    private var account: Int? { AuthStore.shared.token == nil ? nil : AuthStore.shared.user?.id }
    private var identified: Bool { AuthStore.shared.token == nil || account != nil }
    private func owns(_ job: Job) -> Bool { identified && job.owner == account }
    private var canDownload: Bool { networkReady && (!Settings.bool("off.wifi", false) || !expensive) }

    init() {
        if FileManager.default.fileExists(atPath: file.path) {
            do {
                guard let size = OfflineFilePolicy.nonEmptyFileSize(file), size <= maxBytes else { throw APIError.badURL }
                let saved = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: file))
                guard saved.jobs.count <= 4000, saved.jobs.allSatisfy({ $0.id.valid }),
                      Set(saved.jobs.map(\.id)).count == saved.jobs.count,
                      saved.jobs.allSatisfy({ saved.catalogs[$0.catalogKey] != nil }) else { throw APIError.badURL }
                jobs = saved.jobs.map { job in
                    var restored = job
                    restored.savedChapters = saved.catalogs[job.catalogKey] ?? []
                    restored.state = job.state.restored
                    return restored
                }
                // Restore first, then let the owner explicitly resume after launch.
                paused = saved.paused || !jobs.isEmpty
            } catch {
                queueBlocked = true
                notice = "Не удалось прочитать очередь. Исходный файл сохранён."
            }
        }
        guard !MacLaunchSmoke.enabled else { return }
        accountObserver = AuthStore.shared.$token.dropFirst().sink { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if !self.jobs.isEmpty || self.worker != nil { self.pauseAll() }
            }
        }
        profileObserver = AuthStore.shared.$user.dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.objectWillChange.send() }
        }
        monitor.pathUpdateHandler = { [weak self] path in
            let ready = path.status == .satisfied, exp = path.isExpensive
            Task { @MainActor in
                guard let self else { return }
                self.networkReady = ready; self.expensive = exp
                if !self.canDownload { self.worker?.cancel() }
                else { self.startIfNeeded() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "yume.mac.download.network"))
    }

    @discardableResult private func persist(_ next: [Job], paused nextPaused: Bool? = nil) -> Bool {
        guard !queueBlocked else { return false }
        do {
            let newPaused = nextPaused ?? paused
            // Store each title's chapter catalog once instead of serializing it for every job.
            var catalogs: [String: [SavedChapter]] = [:]
            let compact = next.map { job -> Job in
                if catalogs[job.catalogKey, default: []].count <= job.savedChapters.count {
                    catalogs[job.catalogKey] = job.savedChapters
                }
                var item = job; item.savedChapters = []; return item
            }
            let bytes = try JSONEncoder().encode(Snapshot(jobs: compact, catalogs: catalogs, paused: newPaused))
            guard next.count <= 4000, bytes.count <= maxBytes else {
                notice = "Очередь слишком большая. Добавьте меньше глав за один раз."
                return false
            }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: file, options: .atomic)
            jobs = next
            paused = newPaused
            return true
        } catch {
            queueBlocked = true
            notice = "Не удалось сохранить очередь. Скачивание остановлено; прежние данные не удалены."
            worker?.cancel()
            return false
        }
    }

    private func visibleJobs(site: LibSite) -> [Job] { jobs.filter { $0.siteKey == site.key && owns($0) } }
    var total: Int { visibleJobs(site: .current).count }
    var failedCount: Int { visibleJobs(site: .current).filter { $0.state == .failed }.count }
    var visibleStatus: String {
        if let current, visibleJobs(site: .current).contains(where: { $0.id == current }) { return status }
        if !paused && total > failedCount && !canDownload { return "Ожидание сети / Wi-Fi" }
        return ""
    }
    func isPending(novel: Anime, chapter: Int, site: LibSite) -> Bool {
        visibleJobs(site: site).contains { $0.id.title == novel.id && $0.id.chapter == chapter && $0.state != .failed }
    }
    func isActive(novel: Anime, chapter: Int, site: LibSite) -> Bool {
        current == OfflineWorkKey(site: site.key, title: novel.id, chapter: chapter)
    }
    func failure(novel: Anime, chapter: Int, site: LibSite) -> String? {
        visibleJobs(site: site).first { $0.id.title == novel.id && $0.id.chapter == chapter && $0.state == .failed }?.error
    }
    func isWriting(novel: Int, store: OfflineStore) -> Bool {
        guard let current, current.title == novel else { return false }
        return (current.site != "ranobe") == (store === OfflineStore.manga)
    }

    func enqueue(novel: Anime, all: [NovelChapter], targets: [NovelChapter], site: LibSite = .current) {
        guard !queueBlocked else { return }
        guard identified, site.isBook else { notice = "Сначала дождитесь подтверждения аккаунта."; return }
        let store = site.isManga ? OfflineStore.manga : OfflineStore.shared
        guard store.accepts(novel, site: site) else { notice = "Конфликт источника. Старые файлы сохранены."; return }
        var next = jobs
        // Prevent two source owners from using the same physical folder before either commits.
        guard !next.contains(where: { $0.novel.id == novel.id && ($0.site.isManga == site.isManga)
            && ($0.siteKey != site.key || $0.novel.slugUrl != novel.slugUrl || !owns($0)) }) else {
            notice = "Этот офлайн-тайтл уже принадлежит другой очереди."; return
        }
        notice = nil
        let chapters = all.map(\.saved)
        for chapter in targets where !store.isDownloaded(novel, chapter.id, site: site) {
            let job = Job(novel: novel, savedChapters: chapters, savedChapter: chapter.saved, siteKey: site.key, owner: account)
            guard job.id.valid else { continue }
            if let index = next.firstIndex(where: { $0.id == job.id }) {
                if next[index].state == .failed { next[index] = job }
            } else { next.append(job) }
        }
        if persist(next, paused: jobs.isEmpty ? false : paused) { startIfNeeded() }
    }

    func cancel(novel: Anime, chapter: Int, site: LibSite) {
        let key = OfflineWorkKey(site: site.key, title: novel.id, chapter: chapter)
        if persist(jobs.filter { $0.id != key || !owns($0) }), current == key { worker?.cancel() }
    }
    func cancelAll() {
        let site = LibSite.current.key
        if persist(jobs.filter { $0.siteKey != site || !owns($0) }), current?.site == site { worker?.cancel() }
    }
    func pauseAll() {
        _ = persist(jobs, paused: true)
        worker?.cancel()
    }
    func networkSettingsChanged() {
        objectWillChange.send()
        if !canDownload { worker?.cancel() }
        else { startIfNeeded() }
    }
    func resumeAll() {
        guard identified else { notice = "Дождитесь загрузки профиля."; return }
        notice = nil
        if persist(jobs, paused: false) { startIfNeeded() }
    }
    func retryFailed() {
        var next = jobs
        for i in next.indices where owns(next[i]) && next[i].siteKey == LibSite.current.key && next[i].state == .failed {
            next[i].state = .queued; next[i].error = nil
        }
        if persist(next, paused: false) { startIfNeeded() }
    }
    @discardableResult private func setState(_ key: OfflineWorkKey, _ state: OfflineWorkState, error: String? = nil) -> Bool {
        var next = jobs
        guard let i = next.firstIndex(where: { $0.id == key }) else { return false }
        next[i].state = state; next[i].error = error
        return persist(next)
    }
    private func startIfNeeded() {
        guard !MacLaunchSmoke.enabled, !paused, !queueBlocked, worker == nil, canDownload,
              jobs.contains(where: { $0.state == .queued && owns($0) }) else { return }
        worker = Task { [weak self] in await self?.run() }
    }
    private func run() async {
        while !Task.isCancelled, !paused, !queueBlocked, canDownload,
              let job = jobs.first(where: { $0.state == .queued && owns($0) }) {
            let available = OfflineWorkPolicy.availableBytes(at: job.store.root)
            guard OfflineWorkPolicy.hasRoom(used: OfflineStore.usedBytes, limit: OfflineStore.limitBytes, available: available) else {
                notice = "Недостаточно места или достигнут лимит. Очередь сохранена."
                _ = persist(jobs, paused: true)
                break
            }
            if job.store.isDownloaded(job.novel, job.chapter.id, site: job.site) {
                guard persist(jobs.filter { $0.id != job.id }) else { break }
                continue
            }
            guard setState(job.id, .running) else { break }
            current = job.id
            status = job.chapter.title
            let token = AuthStore.shared.token
            do {
                try await download(job, token: token)
                try Task.checkCancellation()
                guard AuthStore.shared.token == token, owns(job) else { throw CancellationError() }
                _ = persist(jobs.filter { $0.id != job.id })
            } catch {
                if jobs.contains(where: { $0.id == job.id && $0.state == .running }) {
                    let interrupted = Task.isCancelled || !owns(job) || AuthStore.shared.token != token
                    _ = setState(job.id, interrupted ? .queued : .failed, error: interrupted ? nil : error.localizedDescription)
                }
            }
            current = nil
            status = ""
        }
        current = nil
        status = ""
        worker = nil
        startIfNeeded()
    }

    /// Качает элементы с «скользящим окном»: как только одна загрузка закончилась, стартует следующая.
    nonisolated static func pool<T>(_ items: [T], width: Int, _ work: @escaping (T) async -> Int) async -> [Int] {
        await withTaskGroup(of: Int.self) { group -> [Int] in
            var out: [Int] = []
            var it = items.makeIterator()
            for _ in 0..<min(width, items.count) {
                if let x = it.next() { group.addTask { await work(x) } }
            }
            while let n = await group.next() {
                out.append(n)
                if Task.isCancelled { group.cancelAll(); continue }
                if let x = it.next() { group.addTask { await work(x) } }
            }
            return out
        }
    }

    nonisolated static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.httpMaximumConnectionsPerHost = 12
        c.timeoutIntervalForRequest = 30
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    private func download(_ job: Job, token: String?) async throws {
        try job.store.claim(job.novel, site: job.site)
        guard let slug = job.novel.slugUrl else { throw APIError.badURL }
        let c = job.chapter
        var received: Data?
        var lastError: Error = APIError.badURL
        for attempt in 0..<3 {
            try Task.checkCancellation()
            guard AuthStore.shared.token == token, owns(job) else { throw CancellationError() }
            do {
                received = try await RequestGate.inBackground {
                    try await AnimelibAPI.shared.rawData(NovelService.chapterPath(slug: slug),
                        query: NovelService.chapterQuery(c), token: token, site: job.site)
                }
                break
            } catch APIError.http(let code, let body) where OfflineWorkPolicy.retryHTTP(code) {
                lastError = APIError.http(code, body)
            } catch let error as URLError where OfflineWorkPolicy.retryNetwork(error) {
                lastError = error
            }
            if attempt < 2 { try await Task.sleep(nanoseconds: OfflineWorkPolicy.delay(attempt: attempt)) }
        }
        guard let raw = received else { throw lastError }
        try Task.checkCancellation()
        guard AuthStore.shared.token == token, owns(job) else { throw CancellationError() }
        guard let root = J.obj(raw) as? [String: Any],
              let d = root["data"] as? [String: Any] else { throw APIError.badURL }
        if job.store === OfflineStore.manga {
            try await downloadManga(job, raw: raw, data: d, token: token)
            return
        }
        let att = (d["attachments"] as? [[String: Any]]) ?? []
        let blocks = ReaderParser.parse(d["content"], attachments: att)
        if blocks.isEmpty {
            throw NSError(domain: "offline", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Текст главы пуст или недоступен"])
        }
        var urls: [URL] = []
        for b in blocks {
            if case .image(_, let u) = b, !urls.contains(u) { urls.append(u) }
        }
        let store = job.store
        let nid = job.novel.id
        try FileManager.default.createDirectory(at: store.folder(nid), withIntermediateDirectories: true)
        let targets: [(URL, URL)] = urls.map { ($0, store.imageFile(novel: nid, chapter: c.id, url: $0)) }
        let sizes = await DownloadManager.pool(targets, width: 6) { t in
            await DownloadManager.fetchImage(t.0, to: t.1)
        }
        try Task.checkCancellation()
        guard sizes.count == targets.count, sizes.allSatisfy({ $0 > 0 }) else {
            throw NSError(domain: "offline", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "Не все иллюстрации главы сохранены. Попробуйте загрузить её ещё раз."
            ])
        }
        let imageBytes = sizes.reduce(0, +)
        if let cover = job.novel.imageURL, store.coverURL(nid) == nil {
            _ = await DownloadManager.fetchImage(cover, to: store.coverFile(nid))
        }
        try Task.checkCancellation()
        guard AuthStore.shared.token == token, owns(job) else { throw CancellationError() }
        try store.record(novel: job.novel, chapters: job.chapters, chapter: c, raw: raw, extraBytes: imageBytes, site: job.site)
    }

    /// Манга: все страницы главы кладём в файлы 〈глава〉_〈номер〉.img. Глава сохраняется, только если скачались все.
    private func downloadManga(_ job: Job, raw: Data, data d: [String: Any], token: String?) async throws {
        let c = job.chapter
        let bases = await RequestGate.inBackground { await MangaImageServers.shared.bases(site: job.site) }
        let pages = MangaService.parse(d, bases: bases, site: job.site)
        if pages.isEmpty || pages.count != ((d["pages"] as? [[String: Any]])?.count ?? 0) {
            throw NSError(domain: "offline", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "У главы нет страниц или она недоступна"])
        }
        let store = job.store
        let nid = job.novel.id
        try FileManager.default.createDirectory(at: store.folder(nid), withIntermediateDirectories: true)
        var bytes = 0
        var failedPages = 0
        let targets: [([URL], URL)] = pages.map { ($0.urls, store.mangaPageFile(nid, c.id, $0.id)) }
        let titleText = c.title
        let totalPages = targets.count
        let referer = job.site.isManga ? job.site.referer : LibSite.manga.referer
        let counter = PageCounter()
        status = "\(titleText) · 0/\(totalPages)"
        let sizes = await DownloadManager.pool(targets, width: expensive ? 4 : 6) { t in
            let n = await DownloadManager.fetchMangaPage(t.0, to: t.1, referer: referer)
            let k = await counter.bump()
            await MainActor.run { DownloadManager.shared.status = "\(titleText) · \(k)/\(totalPages)" }
            return n
        }
        if Task.isCancelled { throw CancellationError() }
        for n in sizes { if n == 0 { failedPages += 1 } else { bytes += n } }
        if failedPages > 0 {
            throw NSError(domain: "offline", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "Не скачалось страниц: \(failedPages). Попробуй ещё раз"])
        }
        if let cover = job.novel.imageURL, store.coverURL(nid) == nil {
            _ = await DownloadManager.fetchImage(cover, to: store.coverFile(nid))
        }
        try Task.checkCancellation()
        guard AuthStore.shared.token == token, owns(job) else { throw CancellationError() }
        try store.record(novel: job.novel, chapters: job.chapters, chapter: c, raw: raw, extraBytes: bytes, site: job.site)
    }

    actor PageCounter {
        private var n = 0
        func bump() -> Int { n += 1; return n }
    }

    nonisolated private static func cachedImageSize(_ file: URL) -> Int? {
        guard let size = OfflineFilePolicy.nonEmptyFileSize(file),
              let image = CGImageSourceCreateWithURL(file as CFURL, nil),
              CGImageSourceGetCount(image) > 0 else { return nil }
        return size
    }

    nonisolated static func fetchMangaPage(_ urls: [URL], to file: URL, referer: String) async -> Int {
        if let size = cachedImageSize(file) { return size }
        let agent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        for round in 0..<2 {
            for u in urls {
                guard !Task.isCancelled else { return 0 }
                var req = URLRequest(url: u)
                req.timeoutInterval = 20
                req.setValue(referer, forHTTPHeaderField: "Referer")
                req.setValue("image/avif,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
                req.setValue(agent, forHTTPHeaderField: "User-Agent")
                if let (data, resp) = try? await RequestGate.engine.data(for: req,
                    session: DownloadManager.session, background: true, retries: 0, coalesce: true) {
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    if code == 429 { return 0 }
                    if (200..<300).contains(code),
                   !data.isEmpty,
                   let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0 {
                    guard !Task.isCancelled else { return 0 }
                    do { try OfflineFilePolicy.writeNonEmpty(data, to: file); return data.count }
                    catch { return 0 }
                    }
                }
            }
            if round == 0 { try? await Task.sleep(nanoseconds: 700_000_000) }
        }
        return 0
    }

    nonisolated static func fetchImage(_ url: URL, to file: URL) async -> Int {
        if let size = cachedImageSize(file) { return size }
        for attempt in 0..<3 {
            guard !Task.isCancelled else { return 0 }
            var req = URLRequest(url: url)
            req.timeoutInterval = 30
            req.setValue("https://ranobelib.me/", forHTTPHeaderField: "Referer")
            if let (data, resp) = try? await RequestGate.engine.data(for: req,
                session: DownloadManager.session, background: true, retries: 0, coalesce: true) {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 429 { return 0 }
                if (200..<300).contains(code), !data.isEmpty, UIImage(data: data) != nil {
                guard !Task.isCancelled else { return 0 }
                do { try OfflineFilePolicy.writeNonEmpty(data, to: file); return data.count }
                catch { return 0 }
                }
            }
            try? await Task.sleep(nanoseconds: UInt64(600_000_000 * (attempt + 1)))
        }
        return 0
    }
}

struct ChapterDownloadButton: View {
    let novel: Anime
    let chapters: [NovelChapter]
    let chapter: NovelChapter
    @ObservedObject private var store = OfflineStore.current
    @ObservedObject private var dl = DownloadManager.shared

    var body: some View {
        let saved = store.isDownloaded(novel, chapter.id, site: .current)
        let queued = dl.isPending(novel: novel, chapter: chapter.id, site: .current)
        Button {
            if queued { dl.cancel(novel: novel, chapter: chapter.id, site: .current) }
            else if !saved { dl.enqueue(novel: novel, all: chapters, targets: [chapter]) }
        } label: {
            Group {
                if saved {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.green)
                } else if queued {
                    if dl.isActive(novel: novel, chapter: chapter.id, site: .current) { ProgressView() }
                    else { Image(systemName: "clock").foregroundStyle(.secondary) }
                } else if dl.failure(novel: novel, chapter: chapter.id, site: .current) != nil {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(Color.orange)
                } else {
                    Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
                }
            }
            .font(.title3)
            .frame(width: 34, height: 34)
        }
        .buttonStyle(.pressable)
    }
}

struct OfflineLibraryView: View {
    @ObservedObject private var store = OfflineStore.current
    @ObservedObject private var dl = DownloadManager.shared
    private var entries: [OfflineEntry] { store.allEntries.filter { store.accepts($0.novel, site: .current) } }
    @State private var confirmAll = false

    var body: some View {
        List {
            if dl.total > 0 || dl.queueBlocked {
                Section("Очередь загрузок") {
                    DownloadBannerView(dl: dl, progress: dl.progress)
                    if let notice = dl.notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
                }
            }
            if entries.isEmpty {
                Text("Пока ничего не скачано. Откройте тайтл и нажмите «Скачать» над списком глав.")
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            }
            ForEach(entries, id: \.novel.id) { e in
                NavigationLink(value: Novel(e.novel)) {
                    HStack(spacing: 12) {
                        RemoteImage(url: store.coverURL(e.novel.id) ?? e.novel.imageURL)
                            .frame(width: 50, height: 74)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(e.novel.displayTitle)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(2)
                            Text("\(e.files.count) гл. · \(fmtBytes(e.files.values.reduce(0, +)))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .listRowBackground(Color.clear)
                .swipeActions {
                    Button(role: .destructive) { store.remove(novel: e.novel.id) } label: {
                        Label("Удалить", systemImage: "trash")
                    }.disabled(dl.isWriting(novel: e.novel.id, store: store))
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Скачанное")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: Novel.self) { NovelDetailView(novel: $0).macPushed(980) }
        .navigationDestination(for: AuthorRef.self) { AuthorView(author: $0).macPushed() }
        .toolbar {
            if !entries.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Удалить всё", role: .destructive) { confirmAll = true }
                }
            }
        }
        .confirmationDialog("Удалить все скачанные главы?", isPresented: $confirmAll, titleVisibility: .visible) {
            Button("Удалить всё", role: .destructive) { store.removeAll() }
        }
    }
}

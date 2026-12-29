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

// MARK: - Манга: страницы и читалка
struct MangaPage: Identifiable, Hashable {
    let id: Int
    let urls: [URL]
    let width: CGFloat
    let height: CGFloat
    var referer: String = LibSite.manga.referer

    var url: URL { urls[0] }
    var ratio: CGFloat { width > 0 && height > 0 ? height / width : 0 }
    var sourceID: String? = nil
    // One-based source ordinal, independent of skipped/unavailable images.
    var sourcePage: Int? = nil
    var pxWidth: CGFloat = 1536
    var stripQuality = false

    var cacheKey: NSString { "\(url.absoluteString)#\(stripQuality ? "strip-hq-v1" : String(Int(pxWidth)))#\(referer)" as NSString }

    func renderedStrip() -> Self {
        var copy = self
        copy.stripQuality = true
        copy.pxWidth = 4096
        return copy
    }

    func rendered(viewport: CGSize, scale: CGFloat, fit: Bool) -> Self {
        var copy = self
        copy.pxWidth = DesktopReaderPolicy.renderWidth(viewport: viewport, scale: scale, ratio: ratio, fit: fit)
        return copy
    }
}

actor MangaImageServers {
    static let shared = MangaImageServers()
    private var cachedBy: [String: [String]] = [:]
    private let fallback = "https://img3.cdnlibs.org"

    func bases(site: LibSite? = nil) async -> [String] {
        let capturedSite = site ?? LibSite.current
        let siteID = capturedSite.id
        if let c = cachedBy[siteID] { return c }
        var list: [String] = []
        let q = [URLQueryItem(name: "fields[]", value: "imageServers")]
        if let data = try? await AnimelibAPI.shared.rawData("/constants", query: q, site: capturedSite),
           let root = J.obj(data) as? [String: Any],
           let d = root["data"] as? [String: Any],
           let arr = d["imageServers"] as? [[String: Any]] {
            let matched = arr.filter { srv in
                guard let ids = srv["site_ids"] as? [Any], !ids.isEmpty else { return true }
                return ids.contains { J.int($0) == Int(siteID) }
            }
            let mine = matched
            // Главный сервер первым, «сжатые» зеркала (мыльные картинки) — в самый конец
            func packed(_ srv: [String: Any]) -> Bool {
                let id = (J.str(srv["id"]) ?? "").lowercased()
                let label = (J.str(srv["label"]) ?? "").lowercased()
                return id.contains("compress") || label.contains("compress") || label.contains("сжат")
            }
            let main = mine.filter { ($0["id"] as? String) == "main" }
            let rest = mine.filter { ($0["id"] as? String) != "main" && !packed($0) }
            let packedList = mine.filter { ($0["id"] as? String) != "main" && packed($0) }
            list = (main + rest + packedList).compactMap { J.str($0["url"]) }
            if !list.isEmpty { cachedBy[siteID] = list + (list.contains(fallback) ? [] : [fallback]) }
        }
        if !list.contains(fallback) { list.append(fallback) }
        return list
    }

    // Use the server preference order directly; no blocking Range probes.
    /// Адрес «как есть»: сервер + путь без правок (так делают сайт и сторонние клиенты).
    static func raw(_ path: String, base: String) -> URL? {
        if URL(string: path)?.scheme != nil { return nil }
        if path.hasPrefix("//"), let host = URL(string: "https:" + path)?.host, host.contains(".") { return nil }
        return URL(string: base + (path.hasPrefix("/") ? path : "/" + path))
    }

    static func resolve(_ path: String, base: String) -> URL? {
        // Путь страницы приходит как «//manga/…»: это часть адреса на сервере картинок, а не хост.
        if let absolute = URL(string: path), let scheme = absolute.scheme {
            return ["http", "https"].contains(scheme.lowercased()) ? absolute : nil
        }
        // "//manga/..." is a server-relative path; a dotted host is protocol-relative.
        if path.hasPrefix("//"), let host = URL(string: "https:" + path)?.host, host.contains(".") {
            return URL(string: "https:" + path)
        }
        var b = base
        while b.hasSuffix("/") { b.removeLast() }
        var p = path
        while p.hasPrefix("/") { p.removeFirst() }
        return URL(string: b + "/" + p)
    }
}

enum MangaService {
    private static func num(_ v: Any?) -> CGFloat {
        if let x = v as? Double { return CGFloat(x) }
        return CGFloat(J.int(v) ?? 0)
    }

    /// Скачанная глава: страницы лежат файлами на телефоне, сеть не нужна.
    @MainActor
    static func localPages(novel: Int, chapter: Int, slug: String? = nil, site: LibSite = LibSite.current) -> [MangaPage]? {
        let store = OfflineStore.manga
        guard let entry = store.entries[novel],
              slug == nil || entry.novel.slugUrl == slug,
              entry.novel.siteIDs?.contains(Int(site.id) ?? -1) == true || (entry.novel.siteIDs == nil && !site.isHentai),
              store.isDownloaded(novel, chapter),
              let data = try? Data(contentsOf: store.chapterFile(novel, chapter)),
              let root = J.obj(data) as? [String: Any],
              let d = root["data"] as? [String: Any] else { return nil }
        let raw = (d["pages"] as? [[String: Any]]) ?? []
        var out: [MangaPage] = []
        for (ordinal, p) in raw.enumerated() {
            guard let path = J.str(p["url"]) ?? J.str(p["image"]) else { continue }
            let f = store.mangaPageFile(novel, chapter, out.count)
            guard FileManager.default.fileExists(atPath: f.path) else { return nil }
            out.append(MangaPage(id: out.count, urls: [f], width: num(p["width"]), height: num(p["height"]), sourceID: sourceID(p, path: path), sourcePage: ordinal + 1))
        }
        return out.isEmpty ? nil : out
    }

    static func pages(slug: String, chapter c: NovelChapter, novelID: Int? = nil,
                      site: LibSite = LibSite.current) async throws -> [MangaPage] {
        if let n = novelID, let local = await localPages(novel: n, chapter: c.id, slug: slug, site: site) { return local }
        let data = try await AnimelibAPI.shared.rawData(NovelService.chapterPath(slug: slug),
                                                        query: NovelService.chapterQuery(c), site: site)
        guard let root = J.obj(data) as? [String: Any],
              let d = root["data"] as? [String: Any] else { throw APIError.badURL }
        let bases = await MangaImageServers.shared.bases(site: site)
        return parse(d, bases: bases, site: site)
    }

    private static func sourceID(_ page: [String: Any], path: String) -> String {
        if let id = J.s(page["id"]) { return "id:" + id }
        if let number = J.s(page["number"]) { return "number:" + number }
        let pathOnly = URLComponents(string: path)?.path ?? path
        return "path:" + pathOnly.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    static func parse(_ d: [String: Any], bases: [String], site: LibSite = LibSite.current) -> [MangaPage] {
        let raw = (d["pages"] as? [[String: Any]]) ?? []
        var out: [MangaPage] = []
        for (ordinal, p) in raw.enumerated() {
            guard let path = J.str(p["url"]) ?? J.str(p["image"]) else { continue }
            var urls: [URL] = []
            for b in bases {
                for u in [MangaImageServers.resolve(path, base: b), MangaImageServers.raw(path, base: b)] {
                    if let u = u, !urls.contains(u) { urls.append(u) }
                }
            }
            if urls.isEmpty { continue }
            out.append(MangaPage(id: out.count, urls: urls, width: num(p["width"]), height: num(p["height"]),
                                 referer: site.isManga ? site.referer : LibSite.manga.referer, sourceID: sourceID(p, path: path), sourcePage: ordinal + 1))
        }
        return out
    }
}

/// Загрузка страниц манги: по одной попытке на каждый адрес, повтор кругом, без дублей.
actor MangaImageStore {
    static let shared = MangaImageStore()
    private struct Flight {
        let id: UUID
        let task: Task<(UIImage?, String), Never>
        var waiters: Set<UUID>
    }
    private var inflight: [String: Flight] = [:]
    private(set) var lastNote = ""
    private var notes: [String: String] = [:]
    func note(for page: MangaPage) -> String { notes[page.cacheKey as String] ?? "Не удалось загрузить страницу" }

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 25
        cfg.httpMaximumConnectionsPerHost = 4
        cfg.urlCache = MangaImageStore.diskCache
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: cfg)
    }()

    private static let agent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    /// Временный кэш просмотренных страниц манги (до 400 МБ). Скачанные главы лежат отдельно.
    nonisolated static let diskCache = URLCache(memoryCapacity: 30_000_000, diskCapacity: 400_000_000)

    func image(for page: MangaPage) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let key = page.cacheKey
        if let c = ImageCache.shared.object(forKey: key) { return c }
        let id = key as String
        let waiter = UUID()
        let flight: Flight
        if var running = inflight[id] {
            running.waiters.insert(waiter)
            inflight[id] = running
            flight = running
        } else {
        let urls = page.urls
        let pxW = page.pxWidth
        let referer = page.referer
        let strip = page.stripQuality
        let t = Task.detached(priority: .userInitiated) { () -> (UIImage?, String) in
            var note = ""
            for u in urls {
                    if Task.isCancelled { return (nil, "Отменено") }
                    if u.isFileURL {
                        if let data = try? Data(contentsOf: u, options: .mappedIfSafe),
                           let img = (strip ? ImageLoader.decodeStrip(data) : ImageLoader.downsampleWidth(data, width: pxW, maxSide: 16000, sharpen: true)) {
                            return (img, "")
                        }
                        note = "файл страницы не читается"
                        continue
                    }
                    var req = URLRequest(url: u)
                    req.setValue(referer, forHTTPHeaderField: "Referer")
                    req.setValue("image/avif,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
                    req.setValue(MangaImageStore.agent, forHTTPHeaderField: "User-Agent")
                    do {
                        let (data, resp) = try await RequestGate.engine.data(for: req, session: MangaImageStore.session, retries: 0, coalesce: true)
                        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                        if code == 429 { return (nil, "CDN ограничил запросы. Повторите после паузы.") }
                        if (200..<300).contains(code) {
                            if let img = (strip ? ImageLoader.decodeStrip(data) : ImageLoader.downsampleWidth(data, width: pxW, maxSide: 16000, sharpen: true)) {
                                return (img, "")
                            }
                            note = "не удалось разобрать картинку (\(data.count) байт, \(resp.mimeType ?? "?"))"
                        } else {
                            note = "HTTP \(code) · \(u.host ?? "")"
                        }
                    } catch {
                        note = error.localizedDescription
                    }
            }
            return (nil, note + "\n" + (urls.first?.absoluteString ?? ""))
        }
        flight = Flight(id: UUID(), task: t, waiters: [waiter])
        inflight[id] = flight
        }
        let r = await withTaskCancellationHandler(operation: { await flight.task.value },
            onCancel: { Task { await self.release(key: id, flightID: flight.id, waiter: waiter, cancel: true) } })
        release(key: id, flightID: flight.id, waiter: waiter, cancel: Task.isCancelled)
        guard !Task.isCancelled else { return nil }
        if r.0 == nil {
            lastNote = r.1
            if notes.count >= 128 { notes.removeAll(keepingCapacity: true) }
            notes[id] = r.1
        } else {
            notes[id] = nil
            if let img = r.0 { ImageCache.store(img, key) }
        }
        return r.0
    }

    private func release(key: String, flightID: UUID, waiter: UUID, cancel: Bool) {
        guard var flight = inflight[key], flight.id == flightID else { return }
        flight.waiters.remove(waiter)
        if flight.waiters.isEmpty {
            inflight[key] = nil
            if cancel { flight.task.cancel() }
        } else {
            inflight[key] = flight
        }
    }

    /// Preferred CDN order is already supplied by MangaService. Never
    /// re-encode or choose the screen-resolution NSImage for export/analysis.
    nonisolated func originalPage(for page: MangaPage) async throws -> DesktopOriginalPage {
        var note = "нет доступного источника"
        var seen = Set<URL>()
        for url in page.urls where seen.insert(url).inserted {
            try Task.checkCancellation()
            do {
                if url.isFileURL {
                    let work = Task.detached(priority: .userInitiated) {
                        try Task.checkCancellation()
                        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
                        return try DesktopOriginalPage(data: bytes)
                    }
                    return try await withTaskCancellationHandler(operation: { try await work.value },
                                                                 onCancel: { work.cancel() })
                }
                var req = URLRequest(url: url)
                req.setValue(page.referer, forHTTPHeaderField: "Referer")
                req.setValue("image/avif,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
                req.setValue(MangaImageStore.agent, forHTTPHeaderField: "User-Agent")
                let (data, response) = try await RequestGate.engine.data(for: req, session: MangaImageStore.session,
                                                                       retries: 0, coalesce: true)
                try Task.checkCancellation()
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 429 { throw DesktopVisionError.limited }
                guard (200..<300).contains(code) else {
                    note = "HTTP \(code)"
                    continue
                }
                return try DesktopOriginalPage(data: data)
            } catch is CancellationError { throw CancellationError() }
            catch DesktopVisionError.limited { throw DesktopVisionError.limited }
            catch {
                try Task.checkCancellation()
                note = error.localizedDescription
            }
        }
        throw DesktopVisionError.unavailable(note)
    }

    /// Только скачивает страницу в дисковый кэш, не декодируя её: память не занимается,
    /// а когда до страницы дойдёт очередь, она откроется из кэша без сети.
    nonisolated func warm(_ page: MangaPage) async {
        if ImageCache.shared.object(forKey: page.cacheKey) != nil { return }
        for u in page.urls {
            if Task.isCancelled || u.isFileURL { return }
            var req = URLRequest(url: u)
            req.setValue(page.referer, forHTTPHeaderField: "Referer")
            req.setValue("image/avif,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
            req.setValue(MangaImageStore.agent, forHTTPHeaderField: "User-Agent")
            if let (_, resp) = try? await RequestGate.engine.data(for: req, session: MangaImageStore.session,
                background: true, retries: 0, coalesce: true),
               let code = (resp as? HTTPURLResponse)?.statusCode {
                if code == 429 || (200..<300).contains(code) { return }
            }
        }
    }
}

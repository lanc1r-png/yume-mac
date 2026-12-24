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

// MARK: - Images (с заголовком Referer)
final class ImageCache {
    static let shared: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = DesktopPerformancePolicy.decodedCacheBytes
        c.countLimit = 800
        return c
    }()

    static func key(_ url: URL, _ px: CGFloat, referer: String? = nil) -> NSString {
        let size = DesktopPerformancePolicy.pixelLimit(Double(px))
        let scope = url.isFileURL ? "" : (referer ?? LibSite.current.referer)
        return "\(url.absoluteString)#\(size)#\(scope)" as NSString
    }

    static func cost(_ img: UIImage) -> Int {
        if let bitmap = img.representations.compactMap({ $0 as? NSBitmapImageRep }).first {
            return DesktopPerformancePolicy.cacheCost(bytesPerRow: bitmap.bytesPerRow, height: bitmap.pixelsHigh)
        }
        let width = DesktopPerformancePolicy.pixelLimit(Double(img.size.width * img.scale), maximum: DesktopPerformancePolicy.stripMaxSide)
        let height = DesktopPerformancePolicy.pixelLimit(Double(img.size.height * img.scale), maximum: DesktopPerformancePolicy.stripMaxSide)
        return DesktopPerformancePolicy.cacheCost(bytesPerRow: width * 4, height: height)
    }

    static func store(_ img: UIImage, _ key: NSString) {
        let bytes = cost(img)
        guard bytes <= DesktopPerformancePolicy.decodedCacheBytes else { return }
        shared.setObject(img, forKey: key, cost: bytes)
    }
}

/// Загрузка картинок: общий дисковый кэш, один запрос на один адрес,
/// декодирование и уменьшение вне главного потока.
actor ImageLoader {
    static let shared = ImageLoader()
    private let session: URLSession
    private struct Flight {
        let id: UUID
        let task: Task<UIImage?, Never>
        var waiters: Set<UUID>
    }
    private var inflight: [String: Flight] = [:]

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = ImageLoader.diskCache
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        cfg.httpMaximumConnectionsPerHost = 4
        cfg.timeoutIntervalForRequest = 20
        session = URLSession(configuration: cfg)
    }

    func clearDisk() { session.configuration.urlCache?.removeAllCachedResponses() }

    /// Дисковый кэш обложек (до 500 МБ).
    nonisolated static let diskCache = URLCache(memoryCapacity: 24 * 1024 * 1024, diskCapacity: 500 * 1024 * 1024, diskPath: "hehe-images")

    /// Сколько занимают оба временных кэша картинок: обложки и просмотренные страницы манги (не скачанные главы).
    nonisolated static var cachesBytes: Int { diskCache.currentDiskUsage + MangaImageStore.diskCache.currentDiskUsage }

    /// Очищает оба кэша картинок: в памяти и на диске. Скачанные главы не трогаются.
    nonisolated static func clearAllCaches() {
        ImageCache.shared.removeAllObjects()
        diskCache.removeAllCachedResponses()
        MangaImageStore.diskCache.removeAllCachedResponses()
        AnimatedLoader.clear()
    }

    func image(_ url: URL, referer: String, maxPixel: CGFloat, background: Bool = false) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let pixel = CGFloat(DesktopPerformancePolicy.pixelLimit(Double(maxPixel)))
        let cacheKey = ImageCache.key(url, pixel, referer: referer)
        if let existing = ImageCache.shared.object(forKey: cacheKey) { return existing }
        let key = "\(cacheKey)#\(background)"
        let waiter = UUID()
        let flight: Flight
        if var running = inflight[key] {
            running.waiters.insert(waiter)
            inflight[key] = running
            flight = running
        } else {
            let session = self.session
            let task = Task.detached(priority: background ? .utility : .userInitiated) { () -> UIImage? in
                for attempt in 0..<3 {
                    guard !Task.isCancelled else { return nil }
                    var req = URLRequest(url: url)
                    req.setValue(referer, forHTTPHeaderField: "Referer")
                    req.setValue("image/*", forHTTPHeaderField: "Accept")
                    if let (data, resp) = try? await RequestGate.engine.data(for: req, session: session,
                        background: background, retries: 0, coalesce: true) {
                        guard !Task.isCancelled else { return nil }
                        let code = (resp as? HTTPURLResponse)?.statusCode ?? 200
                        if (200..<300).contains(code), let img = ImageLoader.downsample(data, maxPixel: pixel) { return img }
                        if (400..<500).contains(code) { return nil }
                    }
                    if attempt < 2 { try? await Task.sleep(nanoseconds: UInt64(500_000_000 * (attempt + 1))) }
                }
                return nil
            }
            flight = Flight(id: UUID(), task: task, waiters: [waiter])
            inflight[key] = flight
        }
        let result = await withTaskCancellationHandler(operation: { await flight.task.value },
            onCancel: { Task { await self.release(key: key, flightID: flight.id, waiter: waiter, cancel: true) } })
        release(key: key, flightID: flight.id, waiter: waiter, cancel: Task.isCancelled)
        guard !Task.isCancelled else { return nil }
        if let result { ImageCache.store(result, cacheKey) }
        return result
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

    /// Для страниц манги: уменьшаем по ширине (не больше width пикселей), а длинным лентам разрешаем большую высоту.
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    /// Маленькие сканы (уже экрана) растягиваем Ланцошем с лёгкой резкостью: так чётче, чем простое увеличение при показе.
    nonisolated static func lanczosUp(_ cg: CGImage, factor: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: cg)
        guard let f = CIFilter(name: "CILanczosScaleTransform") else { return nil }
        f.setValue(input, forKey: kCIInputImageKey)
        f.setValue(factor, forKey: kCIInputScaleKey)
        f.setValue(1.0, forKey: kCIInputAspectRatioKey)
        guard var out = f.outputImage else { return nil }
        if let sh = CIFilter(name: "CISharpenLuminance") {
            sh.setValue(out, forKey: kCIInputImageKey)
            sh.setValue(0.4, forKey: kCIInputSharpnessKey)
            out = sh.outputImage ?? out
        }
        return ciContext.createCGImage(out, from: out.extent)
    }

    nonisolated static func downsampleWidth(_ data: Data, width: CGFloat, maxSide: CGFloat, sharpen: Bool = false) -> UIImage? {
        let srcOpts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithData(data as CFData, srcOpts) else { return nil }
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let pw = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let ph = props[kCGImagePropertyPixelHeight] as? CGFloat, pw > 0, ph > 0 else {
            return downsample(data, maxPixel: 4096)
        }
        // Обычные страницы держим крупнее, чтобы при зуме не мылились; длинные ленты — как было.
        let target = CGFloat(DesktopPerformancePolicy.pixelLimit(Double(width)))
        // Маленький скан и обычная страница: увеличиваем с резкостью (не больше чем в 2,5 раза и до 8192 px по длинной стороне)
        let enabled = (UserDefaults.standard.object(forKey: "manga.mac.sharpen") as? Bool) ?? true
        if sharpen, enabled, pw < target * 0.9 {
            let factor = min(target / pw, 2.5)
            if factor > 1.15, max(pw, ph) * factor <= 8192,
               Double(pw * ph * factor * factor) * 4 <= Double(DesktopPerformancePolicy.renderedPageBytes),
               let base = downsample(data, maxPixel: max(pw, ph)), let cg = base.cgImage,
               let up = lanczosUp(cg, factor: factor) {
                return UIImage(cgImage: up)
            }
        }
        let side = DesktopPerformancePolicy.pageSide(width: Double(pw), height: Double(ph),
            targetWidth: Double(target), maxSide: Double(maxSide))
        return downsample(data, maxPixel: CGFloat(side), maxAllowed: 16000)
    }

    /// Never artificially upscale webtoon artwork. Decode at source resolution
    /// up to the strip-specific safety budget; display tiles avoid one enormous GPU texture.
    nonisolated static func decodeStrip(_ data: Data) -> UIImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let h = props[kCGImagePropertyPixelHeight] as? CGFloat else { return nil }
        let side = DesktopPerformancePolicy.stripSide(width: Double(w), height: Double(h))
        return downsample(data, maxPixel: CGFloat(side), maxAllowed: DesktopPerformancePolicy.stripMaxSide)
    }

    nonisolated static func downsample(_ data: Data, maxPixel: CGFloat, maxAllowed: Int = 8192) -> UIImage? {
        let srcOpts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithData(data as CFData, srcOpts) else { return nil }
        let opts = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: DesktopPerformancePolicy.pixelLimit(Double(maxPixel), maximum: maxAllowed)
        ] as CFDictionary
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts) else { return nil }
        return UIImage(cgImage: cg)
    }
}

extension ImageLoader {
    /// Заранее подгружает обложки, которые ещё не показаны на экране.
    nonisolated static func prefetch(_ urls: [URL], maxPixel: CGFloat = 480, referer: String = LibSite.current.referer) {
        let list = Array(urls.prefix(16))
        guard !list.isEmpty else { return }
        Task.detached(priority: .utility) {
            var start = 0
            while start < list.count {
                let chunk = Array(list[start..<min(start + 2, list.count)])
                start += 2
                await withTaskGroup(of: Void.self) { group in
                    for u in chunk {
                        group.addTask {
                            let key = ImageCache.key(u, maxPixel, referer: referer)
                            if ImageCache.shared.object(forKey: key) != nil { return }
                            if let img = await ImageLoader.shared.image(u, referer: referer, maxPixel: maxPixel, background: true) {
                                ImageCache.store(img, key)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Анимированные картинки (GIF, WebP, APNG)
enum AnimatedLoader {
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = DesktopPerformancePolicy.animatedCacheBytes
        c.countLimit = 16
        return c
    }()

    static func clear() { cache.removeAllObjects() }

    static func cached(_ url: URL, _ px: CGFloat, referer: String) -> UIImage? {
        cache.object(forKey: ImageCache.key(url, px, referer: referer))
    }

    static func load(_ url: URL, maxPixel: CGFloat, referer: String) async -> UIImage? {
        let key = ImageCache.key(url, maxPixel, referer: referer)
        if let c = cache.object(forKey: key) { return c }
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            var req = URLRequest(url: url)
            req.setValue(referer, forHTTPHeaderField: "Referer")
            req.setValue("image/*", forHTTPHeaderField: "Accept")
            guard let (data, resp) = try? await RequestGate.engine.data(for: req, session: .shared, coalesce: true),
                  !Task.isCancelled,
                  (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true
            else { return nil }
            return AnimatedLoader.decode(data, maxPixel: maxPixel)
        }
        let img = await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
        guard !Task.isCancelled else { return nil }
        if let img {
            let frames = img.animationFrames ?? [img]
            var bytes = 0
            for frame in frames {
                let (next, overflow) = bytes.addingReportingOverflow(ImageCache.cost(frame))
                if overflow { bytes = Int.max; break }
                bytes = next
            }
            if bytes <= DesktopPerformancePolicy.animatedCacheBytes { cache.setObject(img, forKey: key, cost: bytes) }
        }
        return img
    }

    nonisolated static func decode(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let n = CGImageSourceGetCount(src)
        guard n > 0 else { return nil }
        let plan = DesktopPerformancePolicy.animation(frameCount: n, requested: Double(maxPixel))
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: plan.pixelLimit
        ]
        if n <= 1 {
            guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
            return UIImage(cgImage: cg)
        }
        // Ключи ImageIO для GIF, WebP и APNG записаны строками: так они есть во всех версиях SDK.
        let dicts = ["{GIF}", "{WebP}", "{PNG}"]
        func delay(_ i: Int) -> Double {
            guard let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [String: Any] else { return 0.1 }
            for name in dicts {
                if let d = props[name] as? [String: Any] {
                    let v = (d["UnclampedDelayTime"] as? Double) ?? (d["DelayTime"] as? Double) ?? 0
                    if v > 0 || d["DelayTime"] != nil || d["UnclampedDelayTime"] != nil {
                        return !v.isFinite || v < 0.02 ? 0.1 : min(v, 60)
                    }
                }
            }
            return 0.1
        }
        // Слишком длинные анимации прореживаем, чтобы не съесть память.
        let step = plan.stride
        var frames: [UIImage] = []
        var usedBytes = 0
        var total = 0.0
        var i = 0
        while i < n && frames.count < plan.maxFrames {
            guard !Task.isCancelled else { return nil }
            if let cg = CGImageSourceCreateThumbnailAtIndex(src, i, opts as CFDictionary) {
                let cost = DesktopPerformancePolicy.cacheCost(bytesPerRow: cg.bytesPerRow, height: cg.height)
                if frames.isEmpty || cost <= DesktopPerformancePolicy.animatedDecodeBytes - usedBytes {
                    frames.append(UIImage(cgImage: cg))
                    usedBytes = min(DesktopPerformancePolicy.animatedDecodeBytes, usedBytes + min(cost, DesktopPerformancePolicy.animatedDecodeBytes))
                }
            }
            let count = min(step, n - i)
            if usedBytes >= DesktopPerformancePolicy.animatedDecodeBytes { break }
            if n <= 2048 {
                for j in i..<(i + count) { total += delay(j) }
            } else {
                // Very large GIFs: use the sampled frame duration instead of parsing thousands of headers.
                total += delay(i) * Double(count)
            }
            i += count
        }
        if frames.isEmpty { return nil }
        if frames.count == 1 { return frames[0] }
        return UIImage.animatedImage(with: frames, duration: max(total, 0.4))
    }
}

struct AnimatedImageView: View {
    let image: UIImage
    var fit = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        if let frames = image.animationFrames, frames.count > 1, image.animationDuration > 0 {
            let total = image.animationDuration
            TimelineView(.animation(minimumInterval: 0.08, paused: reduceMotion || scenePhase != .active)) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: total)
                let i = reduceMotion ? 0 : min(Int(t / total * Double(frames.count)), frames.count - 1)
                Image(nsImage: frames[i]).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
            }
        } else {
            Image(nsImage: image).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
        }
    }
}

/// Как RemoteImage, но GIF и другие анимации воспроизводятся.
struct AnimatedRemoteImage: View {
    let url: URL?
    var maxPixel: CGFloat = 400
    /// Показать целиком (без обрезки), для просмотра на весь экран
    var fit = false
    @State private var image: UIImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("set.platform") private var platform = "anime"

    var body: some View {
        Rectangle().fill(fit ? AnyShapeStyle(Color.clear) : AnyShapeStyle(.quaternary))
            .overlay {
                if let image { AnimatedImageView(image: image, fit: fit).transition(.opacity) }
            }
            .clipped()
            .task(id: "\(url?.absoluteString ?? "")|\(maxPixel)|\(platform)") {
                image = nil
                guard let url else { return }
                let referer = LibSite.current.referer
                if let c = AnimatedLoader.cached(url, maxPixel, referer: referer) { image = c; return }
                if let img = await AnimatedLoader.load(url, maxPixel: maxPixel, referer: referer), !Task.isCancelled {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { image = img }
                }
            }
    }
}

struct RemoteImage: View {
    let url: URL?
    var maxPixel: CGFloat = 480
    var referer: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?
    @State private var failed = false
    @AppStorage("set.platform") private var platform = "anime"

    var body: some View {
        Rectangle().fill(.quaternary)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill().transition(.opacity).allowsHitTesting(false)
                } else if failed {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .task(id: "\(url?.absoluteString ?? "")|\(referer ?? platform)|\(maxPixel)") { await load() }
    }

    private func load() async {
        image = nil; failed = false
        guard let url else { failed = true; return }
        if url.isFileURL {
            // Скачанная обложка: читаем и уменьшаем в фоне, а не целиком на главном потоке.
            let key = ImageCache.key(url, maxPixel)
            if let cached = ImageCache.shared.object(forKey: key) { image = cached; return }
            let px = maxPixel
            let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard !Task.isCancelled, let d = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
                return ImageLoader.downsample(d, maxPixel: px)
            }
            let img = await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
            guard !Task.isCancelled else { return }
            if let img { ImageCache.store(img, key); image = img } else { failed = true }
            return
        }
        let source = referer ?? LibSite.current.referer
        let key = ImageCache.key(url, maxPixel, referer: source)
        if let cached = ImageCache.shared.object(forKey: key) { image = cached; failed = false; return }
        image = nil
        failed = false
        if let img = await ImageLoader.shared.image(url, referer: source, maxPixel: maxPixel), !Task.isCancelled {
            ImageCache.store(img, key)
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { image = img }
        } else if !Task.isCancelled {
            failed = true
        }
    }
}

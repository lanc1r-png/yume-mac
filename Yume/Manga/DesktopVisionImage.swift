import AppKit
import SwiftUI
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

enum DesktopVisionMode: String, CaseIterable, Identifiable, Hashable {
    case magnifier, bubbles, panels
    var id: String { rawValue }
    var title: String {
        switch self {
        case .magnifier: return "Умная лупа"
        case .bubbles: return "Smart Bubble 2.0"
        case .panels: return "Панельное чтение"
        }
    }
    var symbol: String {
        switch self {
        case .magnifier: return "magnifyingglass"
        case .bubbles: return "bubble.left"
        case .panels: return "rectangle.split.2x2"
        }
    }
}

struct DesktopVisionPage {
    let image: CGImage
    let regions: [CGRect]
    let fallback: Bool
    let raster: DesktopVisionRaster?
    let detailed: Bool
}

struct DesktopVisionRaster {
    let bytes: [UInt8]
    let width: Int
    let height: Int
}

enum DesktopVisionImages {
    // No full-resolution decoded bitmap retained across pages. Vision receives
    // a bounded local thumbnail, while export receives the original bytes.
    static func load(_ page: MangaPage, mode: DesktopVisionMode, rtl: Bool) async throws -> DesktopVisionPage {
        try Task.checkCancellation()
        var source: DesktopOriginalPage?
        var sourceError: Error?
        do { source = try await MangaImageStore.shared.originalPage(for: page) }
        catch { sourceError = error }
        try Task.checkCancellation()
        let cached = ImageCache.shared.object(forKey: page.cacheKey)?.cgImage
        guard source != nil || cached != nil else { throw sourceError ?? DesktopVisionError.invalidImage }
        let data = source?.data
        let work = Task.detached(priority: .userInitiated) { () throws -> DesktopVisionPage in
            try Task.checkCancellation()
            let detail = data.flatMap { decode($0) }
            guard let image = detail ?? cached else { throw DesktopVisionError.invalidImage }
            try Task.checkCancellation()
            switch mode {
            case .magnifier:
                return DesktopVisionPage(image: image, regions: [], fallback: false, raster: nil, detailed: detail != nil)
            case .bubbles:
                let rects = textBoxes(image)
                try Task.checkCancellation()
                return DesktopVisionPage(image: image, regions: ReaderVisionPolicy.ordered(rects, rtl: rtl),
                                         fallback: rects.isEmpty, raster: raster(image, highResolution: true), detailed: detail != nil)
            case .panels:
                let ratio = CGFloat(image.height) / CGFloat(max(1, image.width))
                let result = raster(image, highResolution: false).map {
                    ReaderVisionPolicy.panels(pixels: $0.bytes, width: $0.width, height: $0.height, rtl: rtl, aspect: ratio)
                } ?? ReaderVisionPolicy.fallback(aspect: ratio)
                try Task.checkCancellation()
                return DesktopVisionPage(image: image, regions: result.rects, fallback: result.usedFallback, raster: nil, detailed: detail != nil)
            }
        }
        return try await withTaskCancellationHandler(operation: { try await work.value }, onCancel: { work.cancel() })
    }

    private static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? NSNumber,
              let h = props[kCGImagePropertyPixelHeight] as? NSNumber else { return nil }
        let limit = ReaderMagnifierGeometry.decodeMaxPixel(width: CGFloat(w.doubleValue), height: CGFloat(h.doubleValue))
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    private static func raster(_ image: CGImage, highResolution: Bool) -> DesktopVisionRaster? {
        guard image.width > 0, image.height > 0 else { return nil }
        let scale = min(1, (highResolution ? 640 : 384) / CGFloat(image.width),
                        (highResolution ? 1024 : 768) / CGFloat(image.height))
        let w = max(1, Int(CGFloat(image.width) * scale)), h = max(1, Int(CGFloat(image.height) * scale))
        var bytes = [UInt8](repeating: 255, count: w * h)
        let worked = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
            return true
        }
        return worked ? DesktopVisionRaster(bytes: bytes, width: w, height: h) : nil
    }

    /// Text rectangle localization only; no OCR strings or external service.
    private static func textBoxes(_ image: CGImage) -> [CGRect] {
        let request = VNDetectTextRectanglesRequest()
        request.reportCharacterBoxes = false
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            let lines = (request.results ?? []).map { observation -> CGRect in
                let r = observation.boundingBox
                return CGRect(x: r.minX, y: 1-r.maxY, width: r.width, height: r.height)
            }
            return ReaderVisionPolicy.bubbles(lines)
        } catch { return [] }
    }

    static func bubble(at point: CGPoint, page: DesktopVisionPage) async -> CGRect? {
        let work = Task.detached(priority: .userInitiated) {
            if let raster = page.raster {
                return ReaderVisionPolicy.bubbleAt(point, pixels: raster.bytes, width: raster.width,
                                                  height: raster.height, hints: page.regions)
            }
            if let i = ReaderVisionPolicy.hit(page.regions, at: point) { return page.regions[i] }
            return ReaderVisionPolicy.bubbleFallback(at: point)
        }
        return await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
    }
}

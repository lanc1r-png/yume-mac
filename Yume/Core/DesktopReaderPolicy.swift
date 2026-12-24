import Foundation
import CoreGraphics

/// Shared, UI-independent rules for the desktop reader.
enum DesktopReaderPolicy {
    static func clamp(_ page: Int, count: Int) -> Int {
        min(max(page, 0), max(count - 1, 0))
    }

    static func restore(index: Int, sourceID: String?, sourceIDs: [String?]) -> Int {
        if let sourceID, let found = sourceIDs.firstIndex(where: { $0 == sourceID }) { return found }
        return clamp(index, count: sourceIDs.count)
    }

    // Use the page crossing the reading line, not merely a realized LazyVStack child.
    static func visiblePage(frames: [Int: CGRect], height: CGFloat) -> Int? {
        guard height > 0 else { return nil }
        let line = height * 0.35
        var bestPage: Int?
        var bestDistance: CGFloat = .infinity
        for (page, frame) in frames {
            guard frame.height > 0 else { continue }
            guard frame.maxY > 0 else { continue }
            guard frame.minY < height else { continue }
            let distance: CGFloat = max(max(frame.minY - line, 0), line - frame.maxY)
            if distance < bestDistance || (distance == bestDistance && page < (bestPage ?? Int.max)) {
                bestPage = page
                bestDistance = distance
            }
        }
        return bestPage
    }

    static func prefetch(page: Int, count: Int, expensive: Bool) -> (near: [Int], disk: [Int]) {
        guard count > 0 else { return ([], []) }
        let p = clamp(page, count: count)
        let near = [p, p + 1, p + 2, p + 3, p - 1].filter { (0..<count).contains($0) }
        let disk = (4...(expensive ? 5 : 10)).map { p + $0 }.filter { $0 < count }
        return (near, disk)
    }

    // Quantization avoids re-decoding on every subpixel during window resizing.
    static func renderWidth(viewport: CGSize, scale: CGFloat, ratio: CGFloat, fit: Bool) -> CGFloat {
        let r = ratio > 0 && ratio.isFinite ? ratio : 1.5
        let w = max(1, viewport.width) * max(1, scale)
        let h = max(1, viewport.height) * max(1, scale)
        let target = fit ? min(w, h / r) : w
        guard target.isFinite else { return 1536 }
        return min(4096, max(256, (target / 256).rounded(.up) * 256))
    }

    static func horizontalTurn(dx: CGFloat, dy: CGFloat, zoom: CGFloat) -> Int? {
        guard zoom <= 1.05, abs(dx) >= 55, abs(dx) > abs(dy) * 1.5 else { return nil }
        return dx > 0 ? 1 : -1
    }
}

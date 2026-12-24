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

    /// Logical page order never changes; only the visual order of a pair does.
    /// Unknown dimensions are treated as standard portrait pages. Existing wide
    /// spreads and exceptionally tall strips occupy their own slot.
    static func canPair(ratio: CGFloat) -> Bool {
        !ratio.isFinite || ratio <= 0 || (ratio > 0.95 && ratio < 2.2)
    }

    static func spreads(ratios: [CGFloat], firstPageAlone: Bool = false) -> [ClosedRange<Int>] {
        var result: [ClosedRange<Int>] = []
        var i = 0
        while i < ratios.count {
            let pair = !(firstPageAlone && i == 0) && i + 1 < ratios.count
                && canPair(ratio: ratios[i]) && canPair(ratio: ratios[i + 1])
            let last = pair ? i + 1 : i
            result.append(i...last)
            i = last + 1
        }
        return result
    }

    static func spread(containing page: Int, in plan: [ClosedRange<Int>]) -> ClosedRange<Int>? {
        plan.first { $0.contains(page) }
    }

    /// The chapter boundary is a logical sentinel, not a real image.
    static func turnSpread(from page: Int, delta: Int, plan: [ClosedRange<Int>], count: Int) -> Int {
        guard count > 0, delta != 0, !plan.isEmpty else { return page }
        if page == count { return delta < 0 ? (plan.last?.lowerBound ?? 0) : count }
        guard let i = plan.firstIndex(where: { $0.contains(page) }) else { return clamp(page, count: count) }
        let target = i + (delta > 0 ? 1 : -1)
        if target >= plan.count { return count }
        if target < 0 { return plan[0].lowerBound }
        return plan[target].lowerBound
    }

    enum PagedTurn: Equatable {
        case stay, page(Int), nextChapter, finished
    }

    /// The sentinel is internal only; crossing the last actual image should
    /// immediately open the next chapter or leave the final image on screen.
    static func pagedTurn(from page: Int, delta: Int, count: Int,
                          spreadPlan: [ClosedRange<Int>]? = nil, hasNextChapter: Bool) -> PagedTurn {
        guard count > 0, (0..<count).contains(page), delta != 0 else { return .stay }
        if delta < 0, let first = spreadPlan?.first, first.contains(page) { return .stay }
        let target = spreadPlan.map { turnSpread(from: page, delta: delta, plan: $0, count: count) }
            ?? (page + (delta > 0 ? 1 : -1))
        if target >= count { return hasNextChapter ? .nextChapter : .finished }
        guard target >= 0, target != page else { return .stay }
        return .page(target)
    }

    static func visualPages(_ range: ClosedRange<Int>, rightToLeft: Bool) -> [Int] {
        let pages = Array(range)
        return rightToLeft ? Array(pages.reversed()) : pages
    }

    /// The seam is drawn exclusively inside the gutter, never over the artwork.
    static func spreadGutterWidth(gap: Double, binding: Bool) -> CGFloat {
        let clamped = gap.isFinite ? min(max(gap, 0), 24) : 8
        return CGFloat(binding ? max(6, clamped) : clamped)
    }

    static func spreadSlot(viewport: CGSize, gap: CGFloat) -> CGSize {
        CGSize(width: max(1, (viewport.width - max(0, gap)) / 2), height: max(1, viewport.height))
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

/// Свои настройки читалки для одного тайтла (как в Mihon). Пока «enabled» выключено, работают общие.
struct MangaTitlePrefs: Codable, Equatable {
    var enabled = false
    var anim = "slide"
    var autoBG = false
    var autoNext = true
    var speed = 60.0
    var dim = 0.0
    var warm = 0.0
    var gray = false
    // Optional fields keep pre-RC2 Codable preferences readable.
    var readingMode: String? = nil
    var spreadRTL: Bool? = nil
    var spreadGap: Double? = nil
    var spreadCover: Bool? = nil
    var spreadBinding: Bool? = nil
}

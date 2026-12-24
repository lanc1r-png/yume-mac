import Foundation

/// Decoded pixel budgets, not the on-disk size of the compressed image.
enum DesktopPerformancePolicy {
    static let decodedCacheBytes = 256 * 1024 * 1024
    static let animatedCacheBytes = 64 * 1024 * 1024
    static let animatedDecodeBytes = 48 * 1024 * 1024
    static let renderedPageBytes = 64 * 1024 * 1024

    static func pixelLimit(_ requested: Double, maximum: Int = 8192) -> Int {
        guard requested.isFinite, requested > 0 else { return 64 }
        return max(1, Int(min(requested.rounded(.up), Double(maximum))))
    }

    /// Keep a full long strip, but constrain its decoded byte size.
    static func pageSide(width: Double, height: Double, targetWidth: Double, maxSide: Double) -> Int {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return 4096 }
        let target = Double(pixelLimit(targetWidth))
        let limit = Double(pixelLimit(maxSide, maximum: 16000))
        let areaScale = sqrt(Double(renderedPageBytes) / 4 / width / height)
        let scale = min(1, target / width, limit / max(width, height), areaScale)
        return max(1, Int(min((max(width, height) * scale).rounded(.down), 16000)))
    }

    // Webtoon strips are tall, not low-resolution thumbnails. Preserve native
    // pixels whenever possible, with an explicit bounded decoded allocation.
    static let stripPageBytes = 96 * 1024 * 1024
    static let stripMaxSide = 32768
    static func stripSide(width: Double, height: Double) -> Int {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return 4096 }
        let scale = min(1, 4096 / width, Double(stripMaxSide) / max(width, height),
                        sqrt(Double(stripPageBytes) / 4 / width / height))
        return max(1, Int(min(Double(stripMaxSide), (max(width, height) * scale).rounded(.down))))
    }

    struct AnimationPlan: Equatable {
        let pixelLimit: Int
        let stride: Int
        let maxFrames: Int
    }

    static func animation(frameCount: Int, requested: Double) -> AnimationPlan {
        let pixels = pixelLimit(requested, maximum: 1024)
        let count = max(1, frameCount)
        let bytes = max(4, pixels * pixels * 4)
        let maxFrames = min(count, max(1, min(90, animatedDecodeBytes / bytes)))
        let step = (count - 1) / maxFrames + 1
        return AnimationPlan(pixelLimit: pixels, stride: step, maxFrames: maxFrames)
    }

    static func cacheCost(bytesPerRow: Int, height: Int) -> Int {
        guard bytesPerRow > 0, height > 0 else { return 0 }
        let (value, overflow) = bytesPerRow.multipliedReportingOverflow(by: height)
        return overflow ? Int.max : value
    }

    static func backupDue(last: Date?, now: Date, interval: TimeInterval = 120) -> Bool {
        guard let last else { return true }
        let age = now.timeIntervalSince(last)
        return age < 0 || age >= interval
    }
}

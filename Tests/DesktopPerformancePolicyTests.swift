import Foundation

@main struct DesktopPerformancePolicyTests {
    static func main() {
        let p = DesktopPerformancePolicy.self
        precondition(p.pixelLimit(.nan) == 64)
        precondition(p.pixelLimit(.infinity) == 64)
        precondition(p.pixelLimit(102.2) == 103)
        precondition(p.pixelLimit(100_000) == 8192)
        precondition(p.pageSide(width: 1000, height: 1500, targetWidth: 1000, maxSide: 16000) == 1500)
        let long = p.pageSide(width: 2000, height: 24000, targetWidth: 2000, maxSide: 16000)
        precondition(long <= 16000)
        let largeSquare = p.pageSide(width: 18000, height: 18000, targetWidth: 8000, maxSide: 16000)
        precondition(largeSquare <= 4096)
        precondition(p.stripSide(width: 720, height: 25000) == 25000)
        precondition(p.stripSide(width: 1080, height: 20000) == 20000)
        precondition(p.stripSide(width: 720, height: 40000) == 32768)
        precondition(p.stripSide(width: 1000, height: 1000) == 1000)
        let hugeStrip = p.stripSide(width: 2400, height: 32000)
        precondition(hugeStrip < 32000 && Double(hugeStrip) * Double(hugeStrip) * 2400 / 32000 * 4 <= Double(p.stripPageBytes))
        let plan = p.animation(frameCount: 4000, requested: 3000)
        precondition(plan.pixelLimit == 1024 && plan.maxFrames == 12 && plan.stride >= 334)
        let small = p.animation(frameCount: 5, requested: 400)
        precondition(small.maxFrames == 5 && small.stride == 1)
        precondition(p.animation(frameCount: Int.max, requested: 100).stride > 0)
        precondition(p.cacheCost(bytesPerRow: Int.max, height: 2) == Int.max)
        precondition(p.cacheCost(bytesPerRow: 1024, height: 512) == 524288)
        let now = Date(timeIntervalSince1970: 1000)
        precondition(p.backupDue(last: nil, now: now))
        precondition(!p.backupDue(last: now.addingTimeInterval(-30), now: now))
        precondition(p.backupDue(last: now.addingTimeInterval(-120), now: now))
        precondition(p.backupDue(last: now.addingTimeInterval(30), now: now))
        print("Desktop performance policy tests passed")
    }
}

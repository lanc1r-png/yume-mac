import Foundation
import CoreGraphics

@main
struct DesktopReaderPolicyTests {
    static func main() {
        let p = DesktopReaderPolicy.self
        precondition(p.clamp(-1, count: 10) == 0)
        precondition(p.clamp(10, count: 10) == 9) // end card isn't a page
        precondition(p.clamp(100, count: 0) == 0)
        precondition(p.restore(index: 8, sourceID: "page-2", sourceIDs: ["page-1", "page-2", "page-3"]) == 1)
        precondition(p.restore(index: 9, sourceID: nil, sourceIDs: ["1", "2"]) == 1)
        precondition(p.restore(index: 0, sourceID: "deleted", sourceIDs: ["1", "2"]) == 0)

        let frames: [Int: CGRect] = [
            0: CGRect(x: 0, y: -1200, width: 900, height: 1100),
            1: CGRect(x: 0, y: -100, width: 900, height: 1600),
            2: CGRect(x: 0, y: 1500, width: 900, height: 600)
        ]
        precondition(p.visiblePage(frames: frames, height: 800) == 1)
        precondition(p.visiblePage(frames: [0: CGRect(x: 0, y: 900, width: 900, height: 1200)], height: 800) == nil)
        precondition(p.visiblePage(frames: [0: CGRect(x: 0, y: -100, width: 900, height: 200),
                                             1: CGRect(x: 0, y: 100, width: 900, height: 2000)], height: 800) == 1)
        let plan = p.prefetch(page: 15, count: 1000, expensive: false)
        precondition(plan.near == [15, 16, 17, 18, 14])
        precondition(plan.disk == Array(19...25))
        precondition(p.prefetch(page: 15, count: 1000, expensive: true).disk == [19, 20])
        precondition(p.prefetch(page: 99, count: 100, expensive: false).near == [99, 98])
        precondition(p.prefetch(page: 0, count: 0, expensive: false).disk.isEmpty)
        let window = CGSize(width: 1200, height: 800)
        precondition(p.renderWidth(viewport: window, scale: 2, ratio: 2, fit: true) == 1024)
        precondition(p.renderWidth(viewport: window, scale: 2, ratio: 2, fit: false) == 2560)
        precondition(p.renderWidth(viewport: CGSize(width: 9999, height: 9999), scale: 2, ratio: 1, fit: false) == 4096)
        precondition(p.horizontalTurn(dx: 65, dy: 8, zoom: 1) == 1)
        precondition(p.horizontalTurn(dx: -65, dy: 8, zoom: 1) == -1)
        precondition(p.horizontalTurn(dx: 65, dy: 60, zoom: 1) == nil)
        precondition(p.horizontalTurn(dx: 65, dy: 8, zoom: 2) == nil)
        let ordinary = p.spreads(ratios: [1.5, 1.6, 1.5, 1.4, 1.5])
        precondition(ordinary == [0...1, 2...3, 4...4])
        precondition(p.visualPages(ordinary[0], rightToLeft: true) == [1, 0])
        precondition(p.visualPages(ordinary[1], rightToLeft: false) == [2, 3])
        precondition(p.spread(containing: 1, in: ordinary) == 0...1)
        precondition(p.turnSpread(from: 1, delta: 1, plan: ordinary, count: 5) == 2)
        precondition(p.turnSpread(from: 3, delta: -1, plan: ordinary, count: 5) == 0)
        precondition(p.turnSpread(from: 4, delta: 1, plan: ordinary, count: 5) == 5)
        precondition(p.turnSpread(from: 5, delta: -1, plan: ordinary, count: 5) == 4)
        precondition(p.turnSpread(from: 0, delta: -1, plan: ordinary, count: 5) == 0)
        precondition(p.spreads(ratios: [1.5, 0.65, 1.5, 1.5, 3.0, 0]) == [0...0, 1...1, 2...3, 4...4, 5...5])
        precondition(p.spreads(ratios: [1.5, 1.5, 1.5, 1.5], firstPageAlone: true) == [0...0, 1...2, 3...3])
        precondition(p.spreads(ratios: []).isEmpty)
        precondition(p.spreads(ratios: [0]) == [0...0])
        precondition(p.spread(containing: 5, in: ordinary) == nil)
        precondition(p.spreadSlot(viewport: window, gap: 8) == CGSize(width: 596, height: 800))
        precondition(p.spreadGutterWidth(gap: 0, binding: false) == 0)
        precondition(p.spreadGutterWidth(gap: 0, binding: true) == 6)
        precondition(p.spreadGutterWidth(gap: 16, binding: true) == 16)
        precondition(p.spreadGutterWidth(gap: 100, binding: true) == 24)
        precondition(p.spreadGutterWidth(gap: .nan, binding: false) == 8)
        // Old title preferences were serialized without the optional RC2 fields.
        let oldJSON = Data(#"{"enabled":true,"anim":"book","autoBG":true,"autoNext":false,"speed":120,"dim":0.2,"warm":0.1,"gray":false}"#.utf8)
        let oldPrefs = try! JSONDecoder().decode(MangaTitlePrefs.self, from: oldJSON)
        precondition(oldPrefs.enabled && oldPrefs.anim == "book" && oldPrefs.speed == 120)
        precondition(oldPrefs.readingMode == nil && oldPrefs.spreadRTL == nil && oldPrefs.spreadGap == nil && oldPrefs.spreadCover == nil && oldPrefs.spreadBinding == nil)
        var newPrefs = oldPrefs
        newPrefs.readingMode = "spread"
        newPrefs.spreadRTL = false
        newPrefs.spreadGap = 12
        newPrefs.spreadCover = true
        newPrefs.spreadBinding = true
        let restoredPrefs = try! JSONDecoder().decode(MangaTitlePrefs.self, from: JSONEncoder().encode(newPrefs))
        precondition(restoredPrefs == newPrefs)
        precondition(p.pagedTurn(from: 4, delta: 1, count: 5, spreadPlan: ordinary, hasNextChapter: true) == .nextChapter)
        precondition(p.pagedTurn(from: 4, delta: 1, count: 5, spreadPlan: ordinary, hasNextChapter: false) == .finished)
        let even = p.spreads(ratios: [1.5, 1.5, 1.5, 1.5])
        precondition(p.pagedTurn(from: 2, delta: 1, count: 4, spreadPlan: even, hasNextChapter: true) == .nextChapter)
        precondition(p.pagedTurn(from: 3, delta: 1, count: 4, spreadPlan: even, hasNextChapter: true) == .nextChapter)
        precondition(p.pagedTurn(from: 1, delta: 1, count: 4, spreadPlan: even, hasNextChapter: true) == .page(2))
        precondition(p.pagedTurn(from: 0, delta: -1, count: 4, hasNextChapter: true) == .stay)
        precondition(p.pagedTurn(from: 1, delta: -1, count: 4, spreadPlan: even, hasNextChapter: true) == .stay)
        precondition(p.pagedTurn(from: 3, delta: -1, count: 4, spreadPlan: even, hasNextChapter: true) == .page(0))
        precondition(p.pagedTurn(from: 0, delta: 1, count: 1, hasNextChapter: true) == .nextChapter)
        precondition(p.pagedTurn(from: 3, delta: 1, count: 4, hasNextChapter: true) == .nextChapter)
        precondition(p.pagedTurn(from: 0, delta: 1, count: 1, hasNextChapter: false) == .finished)
        precondition(p.pagedTurn(from: 0, delta: 1, count: 0, hasNextChapter: true) == .stay)
        precondition(p.stripWidth(preferred: 760, viewport: 1400) == 760)
        precondition(p.stripWidth(preferred: 1200, viewport: 640) == 640)
        precondition(p.stripWidth(preferred: .nan, viewport: 1200) == 760)
        precondition(p.stripWidth(preferred: 9999, viewport: 3000) == 1800)
        precondition(p.stripStep(offset: 0, viewport: 1000, document: 5000, forward: true, hasNextChapter: true) == .scroll(880))
        precondition(p.stripStep(offset: 3500, viewport: 1000, document: 5000, forward: true, hasNextChapter: true) == .scroll(4000))
        precondition(p.stripStep(offset: 4000, viewport: 1000, document: 5000, forward: true, hasNextChapter: true) == .nextChapter)
        precondition(p.stripStep(offset: 4000, viewport: 1000, document: 5000, forward: true, hasNextChapter: false) == .finished)
        precondition(p.stripStep(offset: 80, viewport: 1000, document: 5000, forward: false, hasNextChapter: true) == .scroll(0))
        precondition(p.stripStep(offset: 0, viewport: 1000, document: 5000, forward: false, hasNextChapter: true) == .stay)
        precondition(p.stripStep(offset: 0, viewport: 1000, document: 500, forward: true, hasNextChapter: true) == .nextChapter)
        let anchor = p.stripZoomAnchor(frame: CGRect(x: 0, y: -500, width: 700, height: 2000), viewport: 1000, widthRatio: 1.5)
        precondition(abs(anchor - 0.4625) < 0.0001)
        let finalFrame = CGRect(x: 0, y: -900, width: 720, height: 1700)
        precondition(p.stripEndReached(lastFrame: finalFrame, viewport: 800, ready: true))
        precondition(!p.stripEndReached(lastFrame: finalFrame, viewport: 800, ready: false))
        precondition(!p.stripEndReached(lastFrame: nil, viewport: 800, ready: true))
        precondition(!p.stripEndReached(lastFrame: CGRect(x: 0, y: -500, width: 720, height: 2000), viewport: 800, ready: true))
        precondition(!p.stripEndReached(lastFrame: CGRect(x: 0, y: -900, width: 720, height: 800), viewport: 800, ready: true))
        precondition(p.stripOffset(origin: 200, document: 5000, viewport: 1000, flipped: true) == 200)
        precondition(p.stripOffset(origin: 200, document: 5000, viewport: 1000, flipped: false) == 3800)
        precondition(p.stripOffset(origin: 3800, document: 5000, viewport: 1000, flipped: false) == 200)
        precondition(p.stripOffset(origin: 5, document: 100, viewport: 500, flipped: false) == 0)
        print("Desktop reader policy tests passed")
    }
}

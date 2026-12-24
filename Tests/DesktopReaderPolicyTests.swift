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
        print("Desktop reader policy tests passed")
    }
}

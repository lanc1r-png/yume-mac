import Foundation
import CoreGraphics

@main struct DesktopNovelPolicyTests {
    static func main() {
        let blocks = [
            NovelSourceAnchor(blockID: 1, offset: 10, length: 10),
            NovelSourceAnchor(blockID: 2, offset: 20, length: 0),
            NovelSourceAnchor(blockID: 3, offset: 20, length: 30)
        ]
        let pages = [
            NovelPageAnchor(offset: 0, length: 19, imageBlockID: nil),
            NovelPageAnchor(offset: 20, length: 0, imageBlockID: 2),
            NovelPageAnchor(offset: 20, length: 30, imageBlockID: nil)
        ]
        precondition(DesktopNovelPolicy.page(at: 21, in: pages) == 2)
        precondition(DesktopNovelPolicy.page(at: 20, imageBlockID: 2, in: pages) == 1)
        precondition(DesktopNovelPolicy.page(at: 19, in: pages) == 2)
        precondition(DesktopNovelPolicy.block(at: 20, in: blocks)?.blockID == 3)
        precondition(DesktopNovelPolicy.visibleBlock([1: CGRect(x: 0, y: -30, width: 300, height: 50),
                    2: CGRect(x: 0, y: 20, width: 300, height: 200)], height: 100) == 1)
        precondition(DesktopNovelPolicy.margin(width: 1200, base: 24, column: 700) == 250)
        precondition(DesktopNovelPolicy.margin(width: 500, base: 24, column: 700) == 24)
        print("Desktop novel tests passed")
    }
}

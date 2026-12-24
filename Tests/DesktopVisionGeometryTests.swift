import Foundation
import CoreGraphics

@main
struct DesktopVisionGeometryTests {
    static func main() {
        let p = DesktopVisionGeometry.self
        let image = CGRect(x: 100, y: -300, width: 400, height: 1600)
        let mouse = CGPoint(x: 300, y: 100)
        precondition(p.focus(at: mouse, in: image) == CGPoint(x: 0.5, y: 0.25))
        precondition(p.focus(at: mouse, in: image.offsetBy(dx: 0, dy: -400)) == CGPoint(x: 0.5, y: 0.5))
        precondition(p.focus(at: CGPoint(x: 40, y: 100), in: image) == nil)
        precondition(p.displayedSize(image: CGSize(width: 400, height: 1600), viewport: CGSize(width: 800, height: 600)) == CGSize(width: 800, height: 3200))
        precondition(p.pixelCrop(CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), width: 1000, height: 2000) == CGRect(x: 250, y: 500, width: 500, height: 1000))
        precondition(p.pixelCrop(CGRect(x: -1, y: -1, width: 0.1, height: 0.1), width: 1000, height: 2000) == nil)
        precondition(p.lensCenter(point: CGPoint(x: 0.25, y: 0.75), image: CGSize(width: 1600, height: 2400), viewport: CGSize(width: 400, height: 400)) == CGPoint(x: 600, y: -400))
        print("Desktop Vision geometry tests passed")
    }
}

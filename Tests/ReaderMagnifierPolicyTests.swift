import Foundation
import CoreGraphics

@main
struct ReaderMagnifierPolicyTests {
    static func main() {
        let v = CGSize(width: 400, height: 600)
        let p = ReaderMagnifierGeometry(viewport: v, image: CGSize(width: 1000, height: 1500), scroll: 0)
        precondition(p.imageRect == CGRect(origin: .zero, size: v))
        precondition(p.point(at: CGPoint(x: 200, y: 300)) == CGPoint(x: 0.5, y: 0.5))
        precondition(p.point(at: CGPoint(x: -10, y: 700)) == CGPoint(x: 0, y: 1))
        let focus = CGPoint(x: 200, y: 300)
        precondition(p.lensCenter(around: focus).y < focus.y)
        precondition(p.lensCenter(around: CGPoint(x: 0, y: 0)).y >= p.diameter / 2)
        for side in [ReaderMagnifierGeometry.Side.above, .below] {
            for y in 1...600 {
                let a=p.lensCenter(around:CGPoint(x:200,y:y-1),side:side)
                let b=p.lensCenter(around:CGPoint(x:200,y:y),side:side)
                precondition(abs(a.y-b.y)<=1.0001)
            }
        }
        // Lens size changes only the lens, not the image or sample location.
        let small=ReaderMagnifierGeometry(viewport:v,image:p.image,scroll:0,lensSize:.small)
        let large=ReaderMagnifierGeometry(viewport:v,image:p.image,scroll:0,lensSize:.large)
        precondition(small.diameter<p.diameter && p.diameter<large.diameter)
        for g in [small,p,large] {
            precondition(g.imageRect==p.imageRect && g.point(at:focus)==p.point(at:focus))
            for y in [CGFloat(0),v.height/2,v.height] {
                for side in [ReaderMagnifierGeometry.Side.above,.below] {
                    let center=g.lensCenter(around:CGPoint(x:0,y:y),side:side)
                    precondition(center.x>=g.diameter/2 && center.x<=v.width-g.diameter/2)
                    precondition(center.y>=g.diameter/2 && center.y<=v.height-g.diameter/2)
                }
            }
        }
        let sample = CGPoint(x: 0.2, y: 0.8)
        let c = p.magnifiedCenter(at: sample, zoom: 3)
        precondition(abs(c.x + (sample.x - 0.5) * p.imageRect.width * 3 - p.diameter / 2) < 0.001)
        precondition(abs(c.y + (sample.y - 0.5) * p.imageRect.height * 3 - p.diameter / 2) < 0.001)
        let tall = ReaderMagnifierGeometry(viewport: v, image: CGSize(width: 1000, height: 10000), scroll: 1)
        precondition(tall.scrollable)
        precondition(tall.imageRect.maxY == v.height)
        precondition(tall.point(at: CGPoint(x: 200, y: 600)).y == 1)
        let wide = ReaderMagnifierGeometry(viewport: v, image: CGSize(width: 2000, height: 1000), scroll: 0)
        precondition(wide.imageRect.midY == 300)
        precondition(wide.focus(CGPoint(x: 0, y: 0)).y == wide.imageRect.minY)
        for width in [100.0, 1000, 4000, 16_000] {
            for height in [100.0, 1600, 8192, 100_000] {
                let w = CGFloat(width), h = CGFloat(height)
                let limit = ReaderMagnifierGeometry.decodeMaxPixel(width: w, height: h)
                let scale = CGFloat(limit) / max(w, h)
                precondition(limit <= 8192 && limit >= 1 && scale <= 1)
                precondition(w * scale * h * scale <= 8_000_001)
            }
        }
        precondition(ReaderMagnifierGeometry.decodeMaxPixel(width: .infinity, height: 1000) == 1)
        print("Reader magnifier geometry tests passed")
    }
}

import Foundation
import CoreGraphics

/// The preview can scroll through an exceptionally tall source without changing
/// the actual reader. The lens samples the point under the finger, not its own
/// displaced on-screen center.
struct ReaderMagnifierGeometry {
    let viewport: CGSize
    let image: CGSize
    let scroll: CGFloat

    enum LensSize: String, CaseIterable, Hashable {
        case small, medium, large
        var title: String {
            switch self {
            case .small: return "Маленькая"
            case .medium: return "Средняя"
            case .large: return "Большая"
            }
        }
        var factor: CGFloat {
            switch self {
            case .small: return 0.75
            case .medium: return 1
            case .large: return 1.28
            }
        }
    }

    let lensSize: LensSize

    init(viewport: CGSize, image: CGSize, scroll: CGFloat, lensSize: LensSize = .medium) {
        self.viewport=viewport; self.image=image; self.scroll=scroll; self.lensSize=lensSize
    }

    var imageRect: CGRect {
        guard viewport.width > 0, viewport.height > 0, image.width > 0, image.height > 0 else { return .zero }
        let fit = min(viewport.width / image.width, viewport.height / image.height)
        let scale = image.height / image.width > 2.2 ? viewport.width / image.width : fit
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        let overflow = max(0, size.height - viewport.height)
        let x = (viewport.width - size.width) / 2
        let y = overflow > 0 ? -overflow * Self.clamp(scroll, 0, 1) : (viewport.height - size.height) / 2
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }
    var scrollable: Bool { imageRect.height > viewport.height + 1 }

    var diameter: CGFloat {
        let factor=lensSize.factor
        return max(0,min(190*factor,viewport.width*0.48*factor,viewport.height*0.44*factor))
    }

    func point(at location: CGPoint) -> CGPoint {
        let r = imageRect
        guard r.width > 0, r.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(x: Self.clamp((location.x - r.minX) / r.width, 0, 1),
                       y: Self.clamp((location.y - r.minY) / r.height, 0, 1))
    }

    func focus(_ location: CGPoint) -> CGPoint {
        let r = imageRect.intersection(CGRect(origin: .zero, size: viewport))
        guard !r.isNull, !r.isEmpty else { return CGPoint(x: viewport.width / 2, y: viewport.height / 2) }
        return CGPoint(x: Self.clamp(location.x, r.minX, r.maxX), y: Self.clamp(location.y, r.minY, r.maxY))
    }

    enum Side: Equatable { case above, below }

    func preferredSide(at focus: CGPoint) -> Side {
        focus.y >= diameter + 22 ? .above : .below
    }

    func lensCenter(around focus: CGPoint, side: Side? = nil) -> CGPoint {
        let radius = diameter / 2
        let above = focus.y - radius - 22
        let below = focus.y + radius + 22
        let preferred = (side ?? preferredSide(at: focus)) == .above ? above : below
        return CGPoint(x: Self.clamp(focus.x, radius, viewport.width - radius),
                       y: Self.clamp(preferred, radius, viewport.height - radius))
    }

    func magnifiedCenter(at point: CGPoint, zoom: CGFloat) -> CGPoint {
        let r = imageRect
        return CGPoint(x: diameter / 2 + (0.5 - point.x) * r.width * zoom,
                       y: diameter / 2 + (0.5 - point.y) * r.height * zoom)
    }

    static func decodeMaxPixel(width: CGFloat, height: CGFloat) -> Int {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return 1 }
        let longest = max(width, height)
        let budget = min(1, 8192 / longest, sqrt(8_000_000 / width / height))
        return max(1, Int((longest * budget).rounded(.down)))
    }

    private static func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        min(max(value, lower), max(lower, upper))
    }
}

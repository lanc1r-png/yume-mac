import Foundation
import CoreGraphics

enum DesktopVisionGeometry {
    // All selection coordinates are normalized, top-left-origin image space.
    static func focus(at location: CGPoint, in displayedImage: CGRect) -> CGPoint? {
        guard displayedImage.width > 0, displayedImage.height > 0,
              displayedImage.contains(location) else { return nil }
        return CGPoint(x: min(1, max(0, (location.x - displayedImage.minX) / displayedImage.width)),
                       y: min(1, max(0, (location.y - displayedImage.minY) / displayedImage.height)))
    }

    static func displayedSize(image: CGSize, viewport: CGSize) -> CGSize {
        guard image.width > 0, image.height > 0, viewport.width > 0, viewport.height > 0 else { return .zero }
        let fit = min(viewport.width / image.width, viewport.height / image.height)
        let scale = image.height / image.width > 2.2 ? viewport.width / image.width : fit
        return CGSize(width: image.width * scale, height: image.height * scale)
    }

    static func pixelCrop(_ box: CGRect, width: Int, height: Int) -> CGRect? {
        guard width > 0, height > 0, let rect = ReaderVisionPolicy.clipped(box) else { return nil }
        let size = CGSize(width: CGFloat(width), height: CGFloat(height))
        let crop = CGRect(x: rect.minX * size.width, y: rect.minY * size.height,
                          width: rect.width * size.width, height: rect.height * size.height)
            .integral.intersection(CGRect(origin: .zero, size: size))
        return crop.isEmpty || crop.isNull ? nil : crop
    }

    // Position an enlarged image so the sampled source point stays at lens center.
    static func lensCenter(point: CGPoint, image: CGSize, viewport: CGSize) -> CGPoint {
        CGPoint(x: viewport.width / 2 + (0.5 - point.x) * image.width,
                y: viewport.height / 2 + (0.5 - point.y) * image.height)
    }
}

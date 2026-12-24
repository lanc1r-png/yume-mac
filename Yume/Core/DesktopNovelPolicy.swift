import Foundation
import CoreGraphics

struct NovelSourceAnchor: Equatable {
    let blockID: Int
    let offset: Int
    let length: Int
}

struct NovelPageAnchor: Equatable {
    let offset: Int
    let length: Int
    let imageBlockID: Int?
}

enum DesktopNovelPolicy {
    static func block(at offset: Int, in anchors: [NovelSourceAnchor]) -> NovelSourceAnchor? {
        // A text offset at a block boundary belongs to the new block, not the preceding one.
        anchors.last(where: { $0.offset <= offset && $0.length > 0 }) ?? anchors.first
    }

    static func page(at offset: Int, imageBlockID: Int? = nil, in pages: [NovelPageAnchor]) -> Int? {
        if let imageBlockID, let exact = pages.firstIndex(where: { $0.imageBlockID == imageBlockID }) { return exact }
        if let text = pages.firstIndex(where: { $0.length > 0 && offset >= $0.offset && offset < $0.offset + $0.length }) {
            return text
        }
        // TextKit may skip line breaks at page boundaries.
        return pages.firstIndex(where: { $0.length > 0 && $0.offset >= offset })
            ?? pages.lastIndex(where: { $0.length > 0 }) ?? pages.indices.first
    }

    static func visibleBlock(_ frames: [Int: CGRect], height: CGFloat) -> Int? {
        frames.filter { $0.value.maxY > 0 && $0.value.minY < height }
            .min { a, b in a.value.minY == b.value.minY ? a.key < b.key : a.value.minY < b.value.minY }?.key
    }

    static func margin(width: CGFloat, base: CGFloat, column: CGFloat) -> CGFloat {
        max(0, min(width / 2 - 25, max(base, (width - column) / 2)))
    }
}

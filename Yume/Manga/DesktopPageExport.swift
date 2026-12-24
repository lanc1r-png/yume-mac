import Foundation
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

/// Source bytes are retained only for an explicit export or a single Vision decode.
struct DesktopOriginalPage {
    let data: Data
    let type: UTType

    init(data: Data) throws {
        guard !data.isEmpty, data.count <= 96 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let id = CGImageSourceGetType(source),
              let type = UTType(id as String), type.conforms(to: .image),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              ((properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0) > 0,
              ((properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0) > 0 else {
            throw DesktopVisionError.invalidImage
        }
        self.data = data
        self.type = type
    }
}

enum DesktopVisionError: LocalizedError {
    case invalidImage, unavailable(String), limited
    var errorDescription: String? {
        switch self {
        case .invalidImage: return "Сервер не вернул поддерживаемое изображение."
        case .unavailable(let message): return "Не удалось получить страницу: \(message)"
        case .limited: return "Сервер ограничил запросы. Попробуйте позже."
        }
    }
}

/// FileExporter writes the exact original compressed resource, not a crop or screenshot.
struct DesktopPageFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.image, .data] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}


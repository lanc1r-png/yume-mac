import Foundation
import UniformTypeIdentifiers

@main
struct DesktopPageExportTests {
    static func main() throws {
        // A 1x1 PNG fixture. Export preserves the compressed source bytes.
        let bytes = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aCloAAAAASUVORK5CYII=")!
        let original = try DesktopOriginalPage(data: bytes)
        precondition(original.type == .png)
        precondition(original.data == bytes)
        precondition(DesktopPageFileDocument(data: original.data).data == bytes)
        do {
            _ = try DesktopOriginalPage(data: Data("<html>404</html>".utf8))
            preconditionFailure("An HTTP error page must not be exported as an image")
        } catch DesktopVisionError.invalidImage {}
        do {
            _ = try DesktopOriginalPage(data: Data())
            preconditionFailure("Empty file accepted")
        } catch DesktopVisionError.invalidImage {}
        print("Desktop source export tests passed")
    }
}

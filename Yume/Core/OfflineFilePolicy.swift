import Foundation

/// Shared disk invariants. Does not change the legacy chapter/manifest format.
enum OfflineFilePolicy {
    static func nonEmptyFileSize(_ url: URL, manager: FileManager = .default) -> Int? {
        // URL.resourceValues may return cached attributes after a write or deletion.
        guard let attrs = try? manager.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let size = (attrs[.size] as? NSNumber)?.intValue, size > 0 else { return nil }
        return size
    }

    static func writeNonEmpty(_ data: Data, to url: URL) throws {
        guard !data.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url, options: .atomic)
        guard nonEmptyFileSize(url) == data.count else { throw CocoaError(.fileWriteUnknown) }
    }

    /// The caller publishes the new manifest in memory only after both writes
    /// succeed. If the manifest write fails, the chapter can be retried/reused.
    static func commitChapter<Manifest: Encodable>(
        _ raw: Data, to chapter: URL, manifest: Manifest, at manifestURL: URL
    ) throws {
        let encoded = try JSONEncoder().encode(manifest)
        try FileManager.default.createDirectory(at: chapter.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try writeNonEmpty(raw, to: chapter)
        try writeNonEmpty(encoded, to: manifestURL)
    }
}

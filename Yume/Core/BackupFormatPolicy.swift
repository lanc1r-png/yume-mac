import Foundation

/// Keeps version 1 readable across the legacy Mac and iPhone applications.
enum BackupFormatPolicy {
    struct Envelope {
        let defaults: [String: Any]
        let files: [String: Data]
        let date: Date?
    }

    static func safeFileName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 255 && !name.hasPrefix(".") &&
        !name.contains("/") && !name.contains("\\") &&
        name.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }

    static func decode(_ data: Data) -> Envelope? {
        guard let root = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              root["app"] as? String == "Yume",
              let defaults = root["defaults"] as? [String: Any] else { return nil }
        // Older backups may not have a version. Never import an unknown future format.
        if let version = root["version"], (version as? Int) != 1 { return nil }
        var files: [String: Data] = [:]
        if let raw = root["files"] {
            guard let decoded = raw as? [String: Data],
                  decoded.keys.allSatisfy(safeFileName) else { return nil }
            files = decoded
        }
        return Envelope(defaults: defaults, files: files, date: root["date"] as? Date)
    }

    /// Checkpoint before importing. New, unique file; never replaces legacy backups.
    static func makeCheckpoint(_ data: Data, in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let url = folder.appendingPathComponent("Before-restore-\(UUID().uuidString).plist")
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }
}

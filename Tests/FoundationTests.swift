import Foundation

@main
struct FoundationTests {
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else { fatalError(message) }
    }

    static func plist(_ value: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
    }

    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("yume-foundation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let chapter = root.appendingPathComponent("7/42.json")
        let manifest = root.appendingPathComponent("manifest.json")
        let raw = Data("{\"data\":{}}".utf8)
        let expected = ["42": raw.count]
        try OfflineFilePolicy.commitChapter(raw, to: chapter, manifest: expected, at: manifest)
        check(OfflineFilePolicy.nonEmptyFileSize(chapter) == raw.count, "chapter missing")
        let recorded = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: manifest))
        check(recorded == expected, "manifest format changed")
        try Data().write(to: chapter)
        check(OfflineFilePolicy.nonEmptyFileSize(chapter) == nil, "empty file counted as saved")
        check(OfflineFilePolicy.nonEmptyFileSize(root) == nil, "directory counted as file")
        let missing = root.appendingPathComponent("missing.img")
        check(OfflineFilePolicy.nonEmptyFileSize(missing) == nil, "missing file counted as saved")
        do {
            try OfflineFilePolicy.commitChapter(raw, to: chapter, manifest: expected, at: root)
            fatalError("manifest error swallowed")
        } catch { }
        do {
            try OfflineFilePolicy.commitChapter(Data(), to: chapter, manifest: ["bad": 1], at: manifest)
            fatalError("empty chapter accepted")
        } catch { }
        let unchanged = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: manifest))
        check(unchanged == expected, "manifest overwritten after failed write")

        let initial: [String: Any] = ["app":"Yume", "version":1, "date":Date(),
                                     "defaults":["history.v1": Data([1, 2])],
                                     "files":["header-1.jpg": Data([3])]]
        let valid = try plist(initial)
        let decoded = BackupFormatPolicy.decode(valid)
        check(decoded != nil && decoded?.files["header-1.jpg"] == Data([3]), "legacy v1 rejected")
        var legacy = initial
        legacy.removeValue(forKey: "version")
        let legacyData = try plist(legacy)
        check(BackupFormatPolicy.decode(legacyData) != nil, "unversioned legacy rejected")
        var future = initial
        future["version"] = 2
        let futureData = try plist(future)
        check(BackupFormatPolicy.decode(futureData) == nil, "future format imported")
        var invalid = initial
        invalid["files"] = ["../session.json": Data([0])]
        let invalidData = try plist(invalid)
        check(BackupFormatPolicy.decode(invalidData) == nil, "unsafe path imported")
        check(BackupFormatPolicy.decode(Data([0, 1, 2])) == nil, "corrupt backup imported")
        check(!BackupFormatPolicy.safeFileName("..") && !BackupFormatPolicy.safeFileName("a\\b"), "unsafe filename allowed")
        let snapshots = root.appendingPathComponent("Backups", isDirectory: true)
        let first = try BackupFormatPolicy.makeCheckpoint(valid, in: snapshots)
        let second = try BackupFormatPolicy.makeCheckpoint(valid, in: snapshots)
        let saved = try Data(contentsOf: first)
        check(first != second && saved == valid, "checkpoint overwritten")
        let external = try BackupFormatPolicy.makeCheckpoint(valid, in: snapshots, preservingExternal: true)
        check(external.lastPathComponent.hasPrefix("Original-external-"), "external source not archived separately")
        let archived = try Data(contentsOf: external)
        check(archived == valid, "external source lost")
        let lifecycle = BackupLifecycleGate()
        check(lifecycle.claimLaunch() && !lifecycle.claimLaunch(), "duplicate startup backup scan")
        check(lifecycle.beginRestore() && !lifecycle.beginRestore(), "concurrent restore accepted")
        check(lifecycle.isRestoring && !lifecycle.didRestore, "premature freeze before checkpoint")
        lifecycle.endRestore()
        check(!lifecycle.isRestoring && lifecycle.beginRestore(), "failed restore cannot be retried")
        lifecycle.markRestored()
        lifecycle.endRestore()
        check(lifecycle.didRestore && !lifecycle.beginRestore(), "restore must require restart")
        print("Foundation regression tests passed")
    }
}

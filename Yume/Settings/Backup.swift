import SwiftUI
import AVKit
import AVFoundation
import Foundation
import WebKit
import Security
import Network
import Combine
import ImageIO
import CoreImage
import UniformTypeIdentifiers
import PhotosUI
#if os(macOS)
import AppKit
#endif

// MARK: - Резервная копия (прогресс, избранное, история, настройки)
enum BackupManager {
    // Root may autosave in a background task while settings imports a backup.
    private static let lock = NSRecursiveLock()
    private static let lifecycle = BackupLifecycleGate()
    private static var checkpointFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Yume/Backups", isDirectory: true)
    }
    private static let prefixes = ["favorites", "history", "progress", "read", "search.", "set.",
                                   "accent.", "reader.", "manga.", "novel.", "off.", "anime.player.",
                                   "activity", "bookmarks", "highlights", "favmeta", "fav.", "friends", "profile.", "quick."]

    private static func allowed(_ key: String) -> Bool {
        if key.hasPrefix("friends.cache") { return false }   // кэш, подтянется заново
        return prefixes.contains { key.hasPrefix($0) }
    }

    static var autoURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Yume-backup.plist")
    }

    static func snapshot() -> [String: Any] {
        let all = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]
        return all.filter { allowed($0.key) }
    }

    static func data(date: Date = Date()) -> Data? {
        var root: [String: Any] = ["app": "Yume", "version": 1, "date": date, "defaults": snapshot()]
        let files = ProfileLook.backupFiles()   // своя шапка/аватарка (фото и GIF)
        if !files.isEmpty { root["files"] = files }
        return try? PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
    }

    // Копия живёт только в папке приложения (Файлы → На iPhone → Yume).
    private static let mineKey = "backup.mine"
    /// Время изменения файла копии, записанной самим приложением: позволяет не читать файл при каждом запуске.
    private static let mineMTimeKey = "backup.mine.mtime"
    private static func fileMTime() -> Double? {
        (try? FileManager.default.attributesOfItem(atPath: autoURL.path)[.modificationDate] as? Date)?.timeIntervalSince1970
    }   // дата последней копии, записанной самим приложением
    /// После восстановления в работающем приложении копии не пишутся, чтобы старые данные в памяти не затёрли файл.
    private static var lastLifecycleAttempt: Date?
    static var didRestore: Bool { lifecycle.didRestore }
    static var isRestoring: Bool { lifecycle.isRestoring }

    /// The launch task is shared by all RootViews; never scan a backup twice.
    static func scanAtLaunch() async -> Date? {
        guard lifecycle.claimLaunch() else { return nil }
        return await Task.detached(priority: .utility) { () -> Date? in
            if let date = externalCopyDate() { return date }
            writeAutoIfDue()
            return nil
        }.value
    }

    /// Coalesce automatic lifecycle snapshots; explicit Share still forces a fresh copy.
    static func writeAutoIfDue() {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        guard !didRestore, !isRestoring, DesktopPerformancePolicy.backupDue(last: lastLifecycleAttempt, now: now) else { return }
        lastLifecycleAttempt = now
        _ = writeAuto()
    }

    private static func fileDate(_ d: Data) -> Date? {
        BackupFormatPolicy.decode(d)?.date
    }

    /// Дата копии в папке приложения, если её положил пользователь (а не записало само приложение).
    static func externalCopyDate() -> Date? {
        lock.lock(); defer { lock.unlock() }
        // Быстрая проверка без чтения файла: если файла нет или он ровно тот, что записали мы сами, читать нечего.
        guard let m = fileMTime() else { return nil }
        if let mine = UserDefaults.standard.object(forKey: mineMTimeKey) as? Double, abs(m - mine) < 0.001 { return nil }
        guard let d = try? Data(contentsOf: autoURL), !d.isEmpty, let fd = fileDate(d) else { return nil }
        return fd
    }

    /// Before acknowledging an external copy, preserve its original bytes in
    /// Application Support. If the archive fails, the external file stays protected.
    private static func acceptExternal() {
        lock.lock(); defer { lock.unlock() }
        guard let m = fileMTime(),
              (UserDefaults.standard.object(forKey: mineMTimeKey) as? Double) != m,
              let d = try? Data(contentsOf: autoURL), let fd = fileDate(d),
              (try? BackupFormatPolicy.makeCheckpoint(d, in: checkpointFolder, preservingExternal: true)) != nil,
              fileMTime() == m else { return }
        UserDefaults.standard.set(fd, forKey: mineKey)
        UserDefaults.standard.set(m, forKey: mineMTimeKey)
    }

    static func keepCurrentData() async {
        await Task.detached(priority: .utility) { acceptExternal() }.value
    }

    /// Пишет копию в папку приложения. Если там лежит чужая (новая) копия, не затирает её.
    @discardableResult
    static func writeAuto() -> URL? {
        lock.lock(); defer { lock.unlock() }
        if didRestore || isRestoring { return nil }
        // A corrupt or newer unrecognized external file must not be overwritten either.
        let existed = FileManager.default.fileExists(atPath: autoURL.path)
        let originalTime = fileMTime()
        if existed {
            guard let m = originalTime,
                  (UserDefaults.standard.object(forKey: mineMTimeKey) as? Double) == m else { return nil }
        }
        let stamp = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        guard let d = data(date: stamp) else { return nil }
        // A copy may have arrived in Documents while we serialized our snapshot.
        guard !didRestore, !isRestoring,
              FileManager.default.fileExists(atPath: autoURL.path) == existed,
              fileMTime() == originalTime else { return nil }
        do {
            try d.write(to: autoURL, options: .atomic)
            UserDefaults.standard.set(stamp, forKey: mineKey)
            if let m = fileMTime() { UserDefaults.standard.set(m, forKey: mineMTimeKey) }
            return autoURL
        } catch {
            return nil
        }
    }

    /// Файл для кнопки «Отправить»: только свежая копия.
    private static func shareURL() -> URL? {
        writeAuto()
    }

    static func prepareShare() async -> URL? {
        await Task.detached(priority: .utility) { shareURL() }.value
    }

    private static var lastAuto: Date? {
        (try? FileManager.default.attributesOfItem(atPath: autoURL.path))?[.modificationDate] as? Date
    }

    static func lastAutoDate() async -> Date? {
        await Task.detached(priority: .utility) { lastAuto }.value
    }

    /// Читает копию из папки приложения.
    private static func readAppFolderCopy() -> (Data?, String) {
        guard FileManager.default.fileExists(atPath: autoURL.path) else {
            return (nil, "в папке приложения нет файла Yume-backup.plist")
        }
        guard let d = try? Data(contentsOf: autoURL), !d.isEmpty else { return (nil, "файл пустой или не читается") }
        return (d, "")
    }

    struct RestoreResult: Sendable {
        let count: Int?
        let message: String
    }

    /// Only model flushing needs the main actor. All parsing, checkpointing,
    /// profile file writes and synchronization run on the backup worker.
    @MainActor static func restoreAppFolderCopy() async -> RestoreResult {
        guard lifecycle.beginRestore() else {
            return RestoreResult(count: nil, message: "Восстановление уже выполняется или нужен перезапуск.")
        }
        defer { lifecycle.endRestore() }
        ProgressStore.shared.flush()
        ReadPosStore.shared.flush()
        ActivityStore.shared.flush()
        return await Task.detached(priority: .userInitiated) {
            restoreOnWorker()
        }.value
    }

    private static func restoreOnWorker() -> RestoreResult {
        lock.lock(); defer { lock.unlock() }
        let (raw, reason) = readAppFolderCopy()
        guard let raw else { return RestoreResult(count: nil, message: reason) }
        guard let envelope = BackupFormatPolicy.decode(raw) else {
            return RestoreResult(count: nil, message: "Некорректный формат резервной копии.")
        }
        // Never replace current data if either safety copy fails.
        guard let checkpoint = data(),
              (try? BackupFormatPolicy.makeCheckpoint(checkpoint, in: checkpointFolder)) != nil,
              (try? BackupFormatPolicy.makeCheckpoint(raw, in: checkpointFolder, preservingExternal: true)) != nil else {
            return RestoreResult(count: nil, message: "Не удалось создать контрольную копию. Проверьте свободное место.")
        }
        // Block model flushes before updating any defaults. The source bytes
        // have been archived and are acknowledged only if they still match.
        lifecycle.markRestored()
        var n = 0
        for (k, v) in envelope.defaults where allowed(k) {
            UserDefaults.standard.set(v, forKey: k)
            n += 1
        }
        ProfileLook.restoreFiles(envelope.files)
        UserDefaults.standard.synchronize()
        // The imported bytes were already archived. Mark only if the source
        // still matches the contents read for this restore.
        if let m = fileMTime(), let current = try? Data(contentsOf: autoURL),
           current == raw, fileMTime() == m {
            if let date = envelope.date { UserDefaults.standard.set(date, forKey: mineKey) }
            UserDefaults.standard.set(m, forKey: mineMTimeKey)
        }
        return RestoreResult(count: n, message: summary(raw))
    }

    /// Что лежит в копии: для сообщения после восстановления.
    static func summary(_ data: Data) -> String {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let defs = root["defaults"] as? [String: Any] else { return "" }
        func count(_ keys: [String]) -> Int {
            keys.reduce(0) { sum, k in
                guard let d = defs[k] as? Data, let a = (try? JSONSerialization.jsonObject(with: d)) as? [Any] else { return sum }
                return sum + a.count
            }
        }
        let fav = count(["favorites.v1", "favorites.novels.v1", "favorites.manga.v1", "favorites.hentai.v1"])
        let hist = count(["history.v1", "history.novels.v1", "history.manga.v1", "history.hentai.v1"])
        var s = "В копии: избранное \(fav), история \(hist)"
        if let d = root["date"] as? Date { s += ", сохранена \(ruDate(d))" }
        return s + "."
    }
}

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.propertyList] }
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ShareSheet: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.zipper").font(.system(size: 38)).foregroundStyle(Theme.accent)
            Text(url.lastPathComponent).font(.headline)
            Text("Файл копии готов.").font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                ShareLink(item: url) { SwiftUI.Label("Поделиться", systemImage: "square.and.arrow.up") }
                Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                Button("Закрыть") { dismiss() }.macDialogCancel { dismiss() }
            }
        }
        .padding(28)
        .frame(minWidth: 420)
    }
}

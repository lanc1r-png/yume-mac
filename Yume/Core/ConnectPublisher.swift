import Foundation
import Combine
import SwiftUI
import YumeCore

/// Explicit, independently revocable sharing. Does not read the auto-sync folder.
@MainActor
final class ConnectPublisher: ObservableObject {
    static let shared = ConnectPublisher()
    private let defaults = UserDefaults.standard
    private let bookmarkKey = "yume.connect.bookmark.v1"
    private let scopeKey = "yume.connect.scope.v1"
    private let deviceKey = "yume.connect.device.v1"
    private let enabledKey = "yume.connect.enabled.v1"
    private let localKey = "yume.connect.localFolder.v1"
    @Published private(set) var hasFolder = false
    @Published private(set) var localFolder = false
    @Published private(set) var hubFailed = false
    @Published private(set) var localFileURL: URL?
    @Published private(set) var enabled = false
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    @Published private(set) var lastPublished: Date?
    private var lastAttempt = Date.distantPast
    private var cleared = false

    private init() {
        localFolder = defaults.bool(forKey: localKey)
        hasFolder = localFolder || defaults.data(forKey: bookmarkKey) != nil
        enabled = hasFolder && defaults.bool(forKey: enabledKey)
    }
    var permitted: Bool {
        guard enabled, let account = try? ContinuityBridge.scope() else { return false }
        return account == defaults.string(forKey: scopeKey)
    }
    private var device: UUID? { defaults.string(forKey: deviceKey).flatMap(UUID.init(uuidString:)) }

    func connect(_ folder: URL) throws {
        guard !hasFolder, !busy else { throw ConnectError.unavailable }
        let scope = try ContinuityBridge.scope()
        let bookmark = try ConnectFiles.bookmark(for: folder)
        configure(scope: scope, bookmark: bookmark, local: false)
    }

    /// The app's own Documents folder needs no picker or persisted external grant.
    func connectLocal() throws {
        guard !hasFolder, !busy else { throw ConnectError.unavailable }
        let scope = try ContinuityBridge.scope()
        _ = try HubLocalFiles.folder(documents: BackupManager.autoURL.deletingLastPathComponent(), kind: .connect, create: true)
        configure(scope: scope, bookmark: nil, local: true)
    }

    private func configure(scope: String, bookmark: Data?, local: Bool) {
        defaults.set(UUID().uuidString, forKey: deviceKey)
        defaults.set(scope, forKey: scopeKey)
        if let bookmark { defaults.set(bookmark, forKey: bookmarkKey) }
        else { defaults.removeObject(forKey: bookmarkKey) }
        defaults.set(local, forKey: localKey)
        defaults.set(true, forKey: enabledKey)
        hasFolder = true; enabled = true; localFolder = local
        hubFailed = false; localFileURL = nil; lastPublished = nil
        cleared = false; lastAttempt = .distantPast
        message = local ? "Локальная папка Yume подключена. Автоматического обмена с другими устройствами нет."
            : "Папка подключена. Разрешена только ограниченная сводка Yume Connect."
    }

    private enum Destination: Sendable {
        case bookmark(Data), local(URL)
        nonisolated func folder() throws -> URL {
            switch self {
            case .bookmark(let data): return try ConnectFiles.folder(for: data)
            case .local(let documents): return try HubLocalFiles.folder(documents: documents, kind: .connect)
            }
        }
    }

    private func selection() throws -> (Destination, UUID, String) {
        guard let id = device, let scope = defaults.string(forKey: scopeKey) else { throw ConnectError.unavailable }
        if localFolder { return (.local(BackupManager.autoURL.deletingLastPathComponent()), id, scope) }
        guard let bookmark = defaults.data(forKey: bookmarkKey) else { throw ConnectError.unavailable }
        return (.bookmark(bookmark), id, scope)
    }

    private func revoke() async throws {
        let (destination, id, scope) = try selection()
        try await Task.detached(priority: .utility) {
            try ConnectFiles.revoke(deviceID: id, scope: scope, from: destination.folder())
        }.value
    }

    private func forgetMetadata() {
        for key in [bookmarkKey, scopeKey, deviceKey, enabledKey, localKey] { defaults.removeObject(forKey: key) }
        enabled = false; hasFolder = false; localFolder = false; cleared = true
        hubFailed = false; lastPublished = nil; localFileURL = nil
    }

    /// Only after publication is disabled and caller explicitly confirms
    /// that an unreachable file can remain in the old folder.
    func forgetUnreachableConnection() {
        guard hasFolder, !enabled, !busy else { return }
        forgetMetadata()
        message = "Подключение забыто. Ранее опубликованный файл мог остаться в старой папке."
    }

    func inspectFolder() async -> HubFolderCheck {
        guard hasFolder else { return .notConfigured }
        guard permitted else { return .blocked }
        guard !busy else { return .busy }
        do {
            let (destination, id, scope) = try selection()
            let remote = try await Task.detached(priority: .utility) {
                try ConnectFiles.readFolder(destination.folder())
            }.value
            guard !Task.isCancelled, permitted, device == id, defaults.string(forKey: scopeKey) == scope else { return .blocked }
            guard !busy else { return .busy }
            guard remote.allSatisfy({ $0.scope == scope }) else { return .unavailable }
            return .readable(remote.count)
        } catch { return .unavailable }
    }

    func disconnect() async {
        guard hasFolder, !busy else { return }
        busy = true; defer { busy = false }
        enabled = false
        defaults.set(false, forKey: enabledKey)
        lastPublished = nil; localFileURL = nil
        do {
            try await revoke()
            forgetMetadata()
            message = "Connect отключён. Файл этого устройства удалён из выбранной папки."
        } catch {
            hubFailed = true
            message = "Публикация выключена, но файл удалить не удалось. Повторите удаление или удалите его в личной папке вручную."
        }
    }

    func publishIfDue(allowData: Bool, force: Bool = false) async {
        guard enabled, !busy, force || Date().timeIntervalSince(lastAttempt) >= 55 else { return }
        guard !Task.isCancelled else { return }
        lastAttempt = Date(); busy = true; defer { busy = false }
        if !permitted {
            lastPublished = nil; localFileURL = nil
            guard !cleared else { return }
            do { try await revoke(); cleared = true; hubFailed = false; message = "Connect приостановлен (аккаунт, приватность или восстановление)." }
            catch { hubFailed = true; message = "Connect приостановлен. Старый файл пока не удалось удалить." }
            return
        }
        guard allowData else {
            if force { message = "Закройте ридер или плеер перед обновлением Connect." }
            return
        }
        do {
            let (destination, id, scope) = try selection()
            let snapshot = try Self.snapshot(device: id, scope: scope)
            cleared = false
            guard permitted, !Task.isCancelled else { return }
            let file = try await Task.detached(priority: .utility) {
                let folder = try destination.folder()
                let file = folder.appendingPathComponent("Yume-Connect-" + id.uuidString + ".json")
                if case .local = destination {
                    guard (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == nil else { throw ConnectError.invalid }
                    if FileManager.default.fileExists(atPath: file.path) { try HubLocalFiles.safeFile(file, maximum: ConnectSnapshot.maxBytes) }
                }
                try ConnectFiles.publish(snapshot, to: folder)
                if case .local = destination { try HubLocalFiles.safeFile(file, maximum: ConnectSnapshot.maxBytes) }
                return file
            }.value
            // A privacy/account transition can occur during coordinated file I/O.
            if !permitted {
                lastPublished = nil; localFileURL = nil
                try await revoke()
                cleared = true; hubFailed = false
                message = "Connect приостановлен."
                return
            }
            cleared = false
            lastPublished = Date(); hubFailed = false
            localFileURL = localFolder ? file : nil
            message = localFolder ? "Локальная сводка обновлена. Передайте файл вручную, если нужно." : "Сводка обновлена."
        } catch {
            hubFailed = true; localFileURL = nil
            message = "Не удалось обновить Connect: " + error.localizedDescription
        }
    }

    private static func native(_ site: ConnectSite) -> LibSite {
        switch site { case .anime: return .anime; case .manga: return .manga; case .ranobe: return .ranobe }
    }
    private static func visible(_ id: Int, _ site: ConnectSite) -> Bool {
        guard (1...499_999_999).contains(id) else { return false }
        #if os(iOS)
        return !PrivacyStore.shared.rules.hidden(id, site: site.rawValue)
        #else
        return true
        #endif
    }
    private static func verifiedStore<T: Decodable>(_ key: String, _ type: T.Type) throws {
        let d = UserDefaults.standard
        guard d.object(forKey: key) != nil else { return }
        guard let bytes = d.data(forKey: key), (try? JSONDecoder().decode(type, from: bytes)) != nil else {
            throw ConnectError.unavailable
        }
    }
    private static func snapshot(device: UUID, scope: String) throws -> ConnectSnapshot {
        guard try ContinuityBridge.scope() == scope else { throw ConnectError.unavailable }
        for key in ["favorites.v1", "favorites.manga.v1", "favorites.novels.v1"] { try verifiedStore(key, [Anime].self) }
        try verifiedStore("favmeta.v1", [String: FavMeta].self)
        let now = ConnectSnapshot.timestamp()
        var favorites: [ConnectFavorite] = []
        var seen = Set<ConnectKey>()
        for site in ConnectSite.allCases {
            let nativeSite = native(site)
            for anime in FavoritesStore.store(for: nativeSite).items where visible(anime.id, site) {
                let key = ConnectKey(site: site, titleID: anime.id)
                guard seen.insert(key).inserted else { continue }
                let meta = FavMetaStore.shared.items[FavMetaStore.key(anime, site: nativeSite)]
                let status = (meta?.status).flatMap { ConnectStatus(rawValue: $0) }
                var unread = 0
                if let total = meta?.count, let seen = meta?.seen,
                   (0...1_000_000).contains(total), (0...1_000_000).contains(seen) { unread = max(0, total - seen) }
                #if os(iOS)
                if let releases = meta?.releases { unread = releases.newCount }
                #endif
                if status == .dropped { unread = 0 }
                let checked = (meta?.checked).flatMap { date -> Int? in
                    let raw = date.timeIntervalSince1970
                    guard raw.isFinite, raw >= 0, raw <= Double(now + 300) else { return nil }
                    return Int(raw)
                }
                let total = (meta?.count).flatMap { (0...1_000_000).contains($0) ? $0 : nil }
                favorites.append(.init(key: key, title: ConnectSnapshot.label(anime.displayTitle), status: status,
                                       unread: min(1_000_000, max(0, unread)), total: total, checkedAt: checked))
            }
        }
        // Keep updates and active/queued titles first when the library exceeds the bound.
        favorites.sort {
            let l = ($0.status == .dropped ? 2 : $0.unread > 0 ? 0 : 1)
            let r = ($1.status == .dropped ? 2 : $1.unread > 0 ? 0 : 1)
            if l != r { return l < r }
            if $0.key.site.rawValue != $1.key.site.rawValue { return $0.key.site.rawValue < $1.key.site.rawValue }
            return $0.key.titleID < $1.key.titleID
        }
        var resume: [ConnectResume] = []
        var historyKeys = Set<ConnectKey>()
        for record in try ContinuityBridge.snapshot() {
            guard let site = ConnectSite(rawValue: record.key.site.rawValue), visible(record.key.titleID, site) else { continue }
            let key = ConnectKey(site: site, titleID: record.key.titleID)
            guard historyKeys.insert(key).inserted else { continue }
            let percent: Int?
            if let p = record.watching, p.duration > 0 { percent = Int(min(100, max(0, p.position / p.duration * 100))) }
            else { percent = record.reading?.percent }
            resume.append(.init(key: key, title: ConnectSnapshot.label(record.title), partID: record.partID,
                                partLabel: ConnectSnapshot.label(record.partLabel), percent: percent,
                                updatedAt: ConnectSnapshot.timestamp(record.updated)))
            if resume.count == ConnectSnapshot.maxResume { break }
        }
        return .init(deviceID: device, scope: scope, generatedAt: now,
                     favorites: Array(favorites.prefix(ConnectSnapshot.maxFavorites)), resume: resume,
                     libraryTruncated: favorites.count > ConnectSnapshot.maxFavorites)
    }

    /// The URL is untrusted. Resolve only current local history and consent.
    func resolve(_ route: ConnectResumeRoute) -> ContinuityRecord? {
        guard permitted, Self.visible(route.key.titleID, route.key.site),
              let records = try? ContinuityBridge.snapshot() else { return nil }
        return records.first {
            $0.key.site.rawValue == route.key.site.rawValue && $0.key.titleID == route.key.titleID && $0.partID == route.partID
        }
    }
}

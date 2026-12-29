import Foundation
import CryptoKit
import YumeCore

/// Adapts the existing local stores without replacing their keys or importing
/// arbitrary dictionaries. Transport sends only typed, opt-in resume records.
@MainActor
enum ContinuityBridge {
    private static let keys = ["progress.v1", "readpos.v1", "history.v1", "history.manga.v1", "history.novels.v1"]

    static func scope() throws -> String {
        #if os(iOS)
        guard !PrivacyStore.shared.rules.enabled, !BackupManager.hasPendingRestore, !BackupManager.restoreNeedsAttention else {
            throw ContinuityError.storageUnavailable
        }
        #else
        guard !BackupManager.didRestore, !BackupManager.isRestoring else { throw ContinuityError.storageUnavailable }
        #endif
        if let id = AuthStore.shared.user?.id {
            let bytes = Data("yume-continuity-account-v1:\(id)".utf8)
            return try checkedScope(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        }
        // Never mix an unresolved authenticated session with guest history.
        guard AuthStore.shared.token == nil else { throw ContinuityError.storageUnavailable }
        return try checkedScope("guest")
    }

    private static let boundKey = "yume.sync.boundScope.v1"
    private static func checkedScope(_ value: String) throws -> String {
        if let bound = UserDefaults.standard.string(forKey: boundKey), bound != value { throw ContinuityError.accountMismatch }
        return value
    }

    static func bindScope(_ expected: String) throws {
        guard try scope() == expected else { throw ContinuityError.accountMismatch }
        UserDefaults.standard.set(expected, forKey: boundKey)
    }

    static func deviceID(for scope: String) -> UUID {
        let key = "yume.sync.device.v1." + scope
        if let saved = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: saved) { return id }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }

    private static func history(_ site: ContinuitySite) -> HistoryStore {
        switch site {
        case .anime: return .shared
        case .manga: return .manga
        case .ranobe: return .novels
        }
    }

    private static func readKey(_ key: ContinuityKey) -> Int {
        key.site == .manga ? -key.titleID : key.titleID
    }

    private static func label(_ value: String, fallback: String) -> String {
        let clean = value.components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let clipped = String(clean.prefix(120))
        return clipped.isEmpty ? fallback : clipped
    }

    private static func reading(_ value: ReadPos, site: ContinuitySite) -> ContinuityReading {
        #if os(iOS)
        var anchor: ContinuityAnchor?
        if site == .ranobe, let old = value.novelAnchor {
            switch old {
            case .start: anchor = .start
            case .end: anchor = .end
            case .textOffset(let n): anchor = .textOffset(n)
            case .block(let n): anchor = .block(n)
            case .illustration(let n): anchor = .illustration(n)
            }
        }
        return .init(position: max(0, value.p), block: max(0, value.b), percent: min(100, max(0, value.pct)),
                     pageCount: site == .manga ? value.n : nil, sourcePage: site == .manga ? value.mangaSourcePage : nil,
                     fraction: site == .manga ? value.mangaFraction : nil, anchor: anchor)
        #else
        let anchor: ContinuityAnchor? = site == .ranobe
            ? (value.continuityAnchor ?? value.novelBlockID.map { .block($0) } ?? .textOffset(max(0, value.p))) : nil
        return .init(position: max(0, value.p), block: max(0, value.b), percent: min(100, max(0, value.pct)),
                     pageCount: site == .manga ? value.n : nil,
                     sourcePage: site == .manga ? value.continuitySourcePage : nil,
                     fraction: site == .manga ? value.continuityFraction : nil, anchor: anchor)
        #endif
    }

    private static func nativeReading(_ value: ContinuityReading, record: ContinuityRecord) -> ReadPos {
        let time = Int(record.updated.timeIntervalSince1970)
        #if os(iOS)
        var anchor: NovelReadingAnchor?
        switch value.anchor {
        case .start?: anchor = .start
        case .end?: anchor = .end
        case .textOffset(let n)?: anchor = .textOffset(n)
        case .block(let n)?: anchor = .block(n)
        case .illustration(let n)?: anchor = .illustration(n)
        case nil: anchor = nil
        }
        return .init(c: record.partID, p: value.position, b: value.block, pct: value.percent, t: time,
                     n: value.pageCount, mangaFraction: value.fraction, mangaSourcePage: value.sourcePage, novelAnchor: anchor)
        #else
        var block: Int?
        switch value.anchor {
        case .block(let n)?, .illustration(let n)?: block = n
        default: break
        }
        return .init(c: record.partID, p: value.position, b: value.block, pct: value.percent, t: time,
                     n: value.pageCount, novelBlockID: block,
                     continuitySourcePage: value.sourcePage, continuityFraction: value.fraction, continuityAnchor: value.anchor)
        #endif
    }

    static func snapshot() throws -> [ContinuityRecord] {
        _ = try scope()
        try checkStorage()
        let now = Date()
        var records: [ContinuityRecord] = []
        for site in ContinuitySite.allCases {
            for item in history(site).items {
                guard let slug = item.anime.slugUrl, ContinuityRecord.safeSlug(slug),
                      (1...499_999_999).contains(item.anime.id) else { continue }
                let key = ContinuityKey(site: site, titleID: item.anime.id)
                let title = label(item.anime.displayTitle, fallback: "Тайтл")
                let part = label(item.episodeTitle, fallback: site == .anime ? "Серия" : "Глава")
                let record: ContinuityRecord
                if site == .anime {
                    var p = ProgressStore.shared.get(item.episodeID) ??
                        WatchProgress(position: 0, duration: 0, updated: item.updated)
                    p.everFinished = p.finished
                    record = .init(key: key, partID: item.episodeID, slug: slug, title: title, partLabel: part,
                                   updated: max(item.updated, p.updated), watching: p)
                } else {
                    guard let pos = ReadPosStore.shared.get(readKey(key)), pos.c == item.episodeID else { continue }
                    record = .init(key: key, partID: item.episodeID, slug: slug, title: title, partLabel: part,
                                   updated: max(item.updated, Date(timeIntervalSince1970: Double(pos.t))),
                                   reading: reading(pos, site: site))
                }
                if record.valid(at: now) { records.append(record) }
            }
        }
        return records.sorted {
            if $0.updated != $1.updated { return $0.updated > $1.updated }
            if $0.key.site.rawValue != $1.key.site.rawValue { return $0.key.site.rawValue < $1.key.site.rawValue }
            return $0.key.titleID < $1.key.titleID
        }
    }

    static func envelope() throws -> ContinuityEnvelope {
        let account = try scope()
        return .init(deviceID: deviceID(for: account), accountScope: account,
                     records: Array(try snapshot().prefix(ContinuityEnvelope.maxRecords)))
    }

    /// Abort if any participating legacy store is unreadable rather than merging
    /// into a silently empty dictionary. Never touch private-source history.
    private static func checkStorage() throws {
        let d = UserDefaults.standard
        for key in keys {
            guard d.object(forKey: key) != nil else { continue }
            guard let bytes = d.data(forKey: key) else { throw ContinuityError.storageUnavailable }
            do {
                if key == "progress.v1" { _ = try JSONDecoder().decode([String: WatchProgress].self, from: bytes) }
                else if key == "readpos.v1" { _ = try JSONDecoder().decode([String: ReadPos].self, from: bytes) }
                else { _ = try JSONDecoder().decode([HistoryItem].self, from: bytes) }
            } catch { throw ContinuityError.storageUnavailable }
        }
        guard ProgressStore.shared.continuityWritable, ReadPosStore.shared.continuityWritable else {
            throw ContinuityError.storageUnavailable
        }
    }

    static func checkpointURL() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("YumeContinuity", isDirectory: true)
            .appendingPathComponent("Last-before-sync.plist")
    }

    /// A v1-compatible local checkpoint. This file is not put in the sync folder.
    private static func checkpoint() throws {
        ProgressStore.shared.flush()
        ReadPosStore.shared.flush()
        try checkStorage()
        guard let url = checkpointURL() else { throw ContinuityError.storageUnavailable }
        let defaults = UserDefaults.standard
        var values: [String: Data] = [:]
        for key in keys { if let bytes = defaults.data(forKey: key) { values[key] = bytes } }
        let raw: [String: Any] = ["app": "Yume", "version": 1, "date": Date(), "defaults": values]
        let bytes = try PropertyListSerialization.data(fromPropertyList: raw, format: .binary, options: 0)
        guard bytes.count <= 16 * 1024 * 1024 else { throw ContinuityError.tooLarge }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url, options: .atomic)
    }

    private static func nativeTitle(_ record: ContinuityRecord) throws -> Anime {
        if let local = history(record.key.site).items.first(where: { $0.anime.id == record.key.titleID }),
           local.anime.slugUrl != nil { return local.anime }
        let safe: [String: Any] = ["id": record.key.titleID, "name": record.title, "slug_url": record.slug]
        return try JSONDecoder().decode(Anime.self, from: JSONSerialization.data(withJSONObject: safe))
    }

    static func apply(_ records: [ContinuityRecord]) throws -> Int {
        _ = try scope()
        try checkStorage()
        let now = Date()
        // Check the raw native stores as well, including positions missing from
        // the recent-history snapshot. Never replace a newer/orphan position.
        var ready: [(ContinuityRecord, Anime)] = []
        for record in records {
            guard record.valid(at: now) else { throw ContinuityError.invalidDocument }
            if let local = history(record.key.site).items.first(where: { $0.anime.id == record.key.titleID }),
               local.updated > record.updated { continue }
            if record.key.site != .anime, let existing = ReadPosStore.shared.get(readKey(record.key)),
               existing.t > Int(record.updated.timeIntervalSince1970) ||
                (existing.t == Int(record.updated.timeIntervalSince1970) && existing.c != record.partID) { continue }
            ready.append((record, try nativeTitle(record)))
        }
        guard !ready.isEmpty else { return 0 }
        try checkpoint()
        var historyItems: [ContinuitySite: [HistoryItem]] = [:]
        for (record, anime) in ready {
            if let p = record.watching { ProgressStore.shared.importContinuity(record.partID, p) }
            if let p = record.reading { ReadPosStore.shared.importContinuity(readKey(record.key), nativeReading(p, record: record)) }
            historyItems[record.key.site, default: []].append(.init(anime: anime, episodeID: record.partID,
                                                                   episodeTitle: record.partLabel, updated: record.updated))
        }
        ProgressStore.shared.flush()
        ReadPosStore.shared.flush()
        for (site, items) in historyItems { history(site).importContinuity(items) }
        return ready.count
    }

    static func showHome(_ site: ContinuitySite) {
        #if os(iOS)
        let defaults = UserDefaults.standard
        let old = defaults.string(forKey: "set.platform") ?? "anime"
        if old != site.rawValue {
            let accent = defaults.string(forKey: "accent.hex") ?? Theme.defaultAccentHex
            defaults.set(accent, forKey: "accent.hex.\(old)")
            PlatformSwitcher.applyAccent(defaults.string(forKey: "accent.hex.\(site.rawValue)") ??
                                          PlatformSwitcher.defaultHex(site.rawValue), platform: site.rawValue)
        }
        #endif
        UserDefaults.standard.set(site.rawValue, forKey: "set.platform")
        AppRouter.shared.tab = 0
    }
}

import Foundation
import Combine
import SwiftUI
import YumeCore

@MainActor
final class EcosystemSync: ObservableObject {
    static let shared = EcosystemSync()
    private let defaults = UserDefaults.standard
    private let bookmarkKey = "yume.ecosystem.folder.v2"
    private let scopeKey = "yume.ecosystem.scope.v2"
    private let libraryKey = "yume.ecosystem.library.v2"
    @Published private(set) var enabled = false
    @Published private(set) var libraryEnabled = false
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    @Published private(set) var lastSuccess: Date?
    @Published private(set) var devices = 0
    @Published private(set) var deviceFiles: [HubDeviceFile] = []
    @Published private(set) var deviceScanAt: Date?
    @Published private(set) var ownDeviceID: UUID?
    @Published private(set) var hubFailed = false
    @Published private(set) var mediaActive = false
    @Published private(set) var conflicts = 0
    @Published private(set) var mergedOpenedChapters: Int? = nil
    @Published private(set) var pendingDeletions: [LibrarySyncRecord] = []
    @Published private(set) var deletionNames: [LibrarySyncKey: String] = [:]
    @Published private(set) var recent: [ContinuityRecord] = []
    @Published var resumeRequest: ContinuityRecord?
    private var activeScenes = Set<UUID>()
    private var readers = Set<UUID>()
    private var retryAt = Date.distantPast
    private var failures = 0
    private var generation = UUID()
    private var claimedResume: ContinuityKey?
    private var changeTask: Task<Void, Never>?
    private var libraryCapture: Task<Void, Never>?

    private init() {
        enabled = defaults.data(forKey: bookmarkKey) != nil
        libraryEnabled = defaults.bool(forKey: libraryKey)
    }

    var readableScope: Bool {
        guard enabled, let current = try? ContinuityBridge.scope() else { return false }
        return current == defaults.string(forKey: scopeKey)
    }

    func connect(_ url: URL, includeLibrary: Bool) throws {
        guard !busy else { throw ContinuityError.storageUnavailable }
        let account = try ContinuityBridge.scope()
        let bookmark = try EcosystemFiles.bookmark(for: url)
        // Do not turn a corrupt library into a deletion snapshot.
        if includeLibrary { _ = try observe(account) }
        try ContinuityBridge.bindScope(account)
        generation = UUID()
        defaults.set(bookmark, forKey: bookmarkKey)
        defaults.set(account, forKey: scopeKey)
        defaults.set(includeLibrary, forKey: libraryKey)
        enabled = true; libraryEnabled = includeLibrary
        retryAt = .distantPast; failures = 0; lastSuccess = nil
        recent = []; pendingDeletions = []; conflicts = 0; devices = 0; mergedOpenedChapters = nil
        deviceFiles = []; deviceScanAt = nil; ownDeviceID = nil; hubFailed = false
        message = "Папка подключена. Первый обмен выполняется при активном приложении."
        requestSoon()
    }

    func disconnect() {
        guard !busy else { return }
        generation = UUID(); changeTask?.cancel(); libraryCapture?.cancel()
        defaults.removeObject(forKey: bookmarkKey)
        defaults.removeObject(forKey: scopeKey)
        defaults.removeObject(forKey: libraryKey)
        enabled = false; libraryEnabled = false; recent = []; pendingDeletions = []
        devices = 0; conflicts = 0; lastSuccess = nil; resumeRequest = nil; mergedOpenedChapters = nil
        deviceFiles = []; deviceScanAt = nil; ownDeviceID = nil; hubFailed = false
        message = "Автообмен выключен. Ранее опубликованные файлы оставлены в выбранной папке."
    }

    var canPublishConnect: Bool { readers.isEmpty }

    /// Confirmed by the UI; always resolve the local current part again.
    func openConnect(_ request: ContinuityRecord) {
        guard readers.isEmpty, let site = ConnectSite(rawValue: request.key.site.rawValue),
              let local = ConnectPublisher.shared.resolve(.init(key: .init(site: site, titleID: request.key.titleID), partID: request.partID)) else {
            AppRouter.shared.toast = "Данные Connect недоступны. Синхронизируйте Yume и закройте ридер."
            return
        }
        claimedResume = nil
        ContinuityBridge.showHome(local.key.site)
        resumeRequest = local
    }

    func enterReader(_ id: UUID) { readers.insert(id); mediaActive = !readers.isEmpty }
    func leaveReader(_ id: UUID) {
        readers.remove(id)
        mediaActive = !readers.isEmpty
        if readers.isEmpty { requestSoon() }
    }

    /// Capture native changes even while offline. The sync pass also reconciles
    /// after waking to recover edits before a crash or force quit.
    func libraryChanged() {
        guard enabled, libraryEnabled else { return }
        libraryCapture?.cancel()
        libraryCapture = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
            guard let self, !Task.isCancelled, self.readableScope, let scope = try? ContinuityBridge.scope() else { return }
            do {
                let before = self.defaults.data(forKey: self.ledgerKey(scope))
                _ = try self.observe(scope)
                if before != self.defaults.data(forKey: self.ledgerKey(scope)) { self.requestSoon() }
            }
            catch { self.hubFailed = true; self.message = error.localizedDescription }
        }
    }

    func requestSoon() {
        guard enabled else { return }
        changeTask?.cancel()
        changeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
            guard !Task.isCancelled, let self else { return }
            await self.sync(force: true, requireActive: true)
        }
    }

    /// The OS owns suspension and termination. Retry on the next active interval;
    /// never install a background entitlement or keep the application alive.
    func runActive() async {
        let scene = UUID()
        activeScenes.insert(scene)
        defer { activeScenes.remove(scene) }
        while !Task.isCancelled {
            await sync()
            await ConnectPublisher.shared.publishIfDue(allowData: readers.isEmpty)
            do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
        }
    }

    private func ledgerKey(_ scope: String) -> String { "yume.ecosystem.ledger.v2." + scope }
    private func observe(_ scope: String) throws -> LibrarySyncLedger {
        var ledger = LibrarySyncLedger()
        let key = ledgerKey(scope)
        if defaults.object(forKey: key) != nil {
            guard let data = defaults.data(forKey: key), data.count <= EcosystemEnvelope.maxBytes else { throw ContinuityError.storageUnavailable }
            ledger = try JSONDecoder().decode(LibrarySyncLedger.self, from: data)
        }
        let previous = ledger
        try ledger.observe(EcosystemLibraryBridge.snapshot())
        if ledger != previous { try persist(ledger, scope: scope) }
        return ledger
    }
    private func persist(_ ledger: LibrarySyncLedger, scope: String) throws {
        try ledger.validate()
        let data = try JSONEncoder().encode(ledger)
        guard data.count <= EcosystemEnvelope.maxBytes else { throw ContinuityError.tooLarge }
        defaults.set(data, forKey: ledgerKey(scope))
    }

    func sync(force: Bool = false, requireActive: Bool = true, approved: [LibrarySyncRecord]? = nil) async {
        guard enabled, !busy else { return }
        guard !requireActive || !activeScenes.isEmpty else { return }
        guard readers.isEmpty else {
            if force { message = "Обмен отложен, пока открыт ридер или плеер." }
            return
        }
        guard force || Date() >= retryAt else { return }
        busy = true
        let stamp = generation
        defer { busy = false }
        var progressApplied = 0, libraryApplied = 0
        do {
            let account = try ContinuityBridge.scope()
            guard account == defaults.string(forKey: scopeKey), let bookmark = defaults.data(forKey: bookmarkKey) else {
                throw ContinuityError.accountMismatch
            }
            let own = ContinuityBridge.deviceID(for: account)
            let includeLibrary = libraryEnabled
            if includeLibrary { _ = try observe(account) }
            let (folder, remote) = try await Task.detached(priority: .utility) {
                let folder = try EcosystemFiles.folder(for: bookmark)
                let remote = try EcosystemFiles.readFolder(folder, excluding: own)
                return (folder, remote)
            }.value
            guard !Task.isCancelled, stamp == generation, readers.isEmpty, try ContinuityBridge.scope() == account,
                  !requireActive || !activeScenes.isEmpty else { return }
            guard remote.allSatisfy({ $0.progress.accountScope == account }) else { throw ContinuityError.accountMismatch }
            let local = try ContinuityBridge.snapshot()
            let plan = ContinuityPlan.merge(local: local, remote: remote.map(\.progress))
            // Recompute after the asynchronous file scan; no suspended preview may
            // overwrite a newly opened chapter or another account's data.
            var ledger: LibrarySyncLedger?
            var libraryPlan: LibrarySyncPlan?
            if includeLibrary {
                let observed = try observe(account)
                ledger = observed
                libraryPlan = LibrarySyncPlan.merge(local: observed.records, remote: remote.compactMap(\.library))
            }
            let removals = libraryPlan?.accepted.filter { $0.value == nil } ?? []
            pendingDeletions = removals
            deletionNames = [:]
            if let ledger {
                let byKey = Dictionary(uniqueKeysWithValues: ledger.records.map { ($0.key, $0) })
                for row in removals {
                    if case .favorite(let x)? = byKey[row.key]?.value { deletionNames[row.key] = x.name }
                    else if case .collection(let x)? = byKey[row.key]?.value { deletionNames[row.key] = x.name }
                    else if case .bookmark(let x)? = byKey[row.key]?.value { deletionNames[row.key] = x.chapterLabel }
                    else if case .favorite(let x)? = byKey[LibrarySyncKey(site: row.key.site, kind: .favorite, identifier: row.key.identifier)]?.value {
                        deletionNames[row.key] = x.name
                    }
                }
            }
            conflicts = plan.conflicts + (libraryPlan?.conflicts ?? 0)
            recordDeviceScan(remote, own: own)
            if let approved, approved != removals {
                message = "Список удалений изменился. Проверьте его и подтвердите заново."
                return
            }
            progressApplied = try ContinuityBridge.apply(plan.accepted)
            if progressApplied > 0 {
                let applied = try ContinuityBridge.snapshot()
                for record in plan.accepted where applied.contains(where: {
                    $0.key == record.key && $0.partID == record.partID && $0.updated >= record.updated
                }) {
                    recent.removeAll { $0.key == record.key }
                    recent.insert(record, at: 0)
                }
                recent = Array(recent.sorted { $0.updated > $1.updated }.prefix(8))
                #if os(iOS)
                WidgetBridge.shared.refresh(force: true)
                #endif
            }
            if var current = ledger, let libraryPlan {
                let changes = libraryPlan.accepted.filter { $0.value != nil || approved != nil }
                // Validate the ledger bound before writing native stores.
                try current.accept(changes)
                guard try JSONEncoder().encode(current).count <= EcosystemEnvelope.maxBytes else { throw ContinuityError.tooLarge }
                _ = try EcosystemEnvelope(progress: ContinuityBridge.envelope(), library: current.records).encoded()
                try EcosystemLibraryBridge.apply(changes)
                libraryApplied = changes.count
                try persist(current, scope: account)
                ledger = current
                mergedOpenedChapters = current.records.reduce(0) { count, row in
                    if case .readHistory(let chapters)? = row.value { return count + chapters.count }
                    return count
                }
                if approved != nil { pendingDeletions = [] }
            }
            let envelope = EcosystemEnvelope(progress: try ContinuityBridge.envelope(), library: ledger?.records)
            _ = try envelope.encoded()
            guard stamp == generation, readers.isEmpty, try ContinuityBridge.scope() == account else { return }
            try await Task.detached(priority: .utility) { try EcosystemFiles.publish(envelope, to: folder) }.value
            guard stamp == generation else { return }
            lastSuccess = Date(); hubFailed = false; failures = 0; retryAt = Date().addingTimeInterval(60)
            message = "Обмен завершён. Прогресс: \(progressApplied), библиотека: \(libraryApplied)."
        } catch {
            guard stamp == generation else { return }
            hubFailed = true
            failures = min(failures + 1, 5)
            retryAt = Date().addingTimeInterval(Double(failures * 60))
            message = "Обмен не завершён: " + error.localizedDescription
            if progressApplied + libraryApplied > 0 {
                message += " Локально применено: \(progressApplied + libraryApplied)."
            }
        }
    }

    private func recordDeviceScan(_ remote: [EcosystemEnvelope], own: UUID) {
        ownDeviceID = own
        deviceFiles = HubDeviceFile.project(remote.map {
            .init(id: $0.progress.deviceID, publishedAt: $0.progress.created,
                  progressCount: $0.progress.records.count, includesLibrary: $0.library != nil)
        }, excluding: own)
        devices = deviceFiles.count
        deviceScanAt = Date()
    }

    /// Read-only diagnostic. Does not merge, publish, mutate ledger or enable sharing.
    func inspectFolder() async -> HubFolderCheck {
        guard enabled else { return .notConfigured }
        guard readableScope else { return .blocked }
        guard !busy else { return .busy }
        let stamp = generation
        do {
            let account = try ContinuityBridge.scope()
            guard let bookmark = defaults.data(forKey: bookmarkKey) else { return .unavailable }
            let own = ContinuityBridge.deviceID(for: account)
            let remote = try await Task.detached(priority: .utility) {
                try EcosystemFiles.readFolder(EcosystemFiles.folder(for: bookmark), excluding: own)
            }.value
            guard !Task.isCancelled, stamp == generation, enabled, readableScope, try ContinuityBridge.scope() == account else { return .blocked }
            guard !busy else { return .busy }
            guard remote.allSatisfy({ $0.progress.accountScope == account }) else { return .unavailable }
            recordDeviceScan(remote, own: own)
            return .readable(remote.count)
        } catch { return .unavailable }
    }

    func open(_ record: ContinuityRecord) {
        guard readableScope, (try? ContinuityBridge.snapshot())?.contains(where: {
            $0.key == record.key && $0.partID == record.partID
        }) == true else { return }
        claimedResume = nil
        ContinuityBridge.showHome(record.key.site)
        resumeRequest = record
    }

    func claimResume(_ record: ContinuityRecord) -> Bool {
        guard claimedResume != record.key else { return false }
        claimedResume = record.key
        return true
    }

    func acknowledgeResume(_ record: ContinuityRecord) {
        recent.removeAll { $0.key == record.key }
        // @Published delivers before storing; clear after the publisher returns.
        Task { @MainActor [weak self] in
            if self?.resumeRequest?.key == record.key { self?.resumeRequest = nil }
        }
    }
}

@MainActor
struct EcosystemReaderGuard: ViewModifier {
    @State private var readerID = UUID()
    func body(content: Content) -> some View {
        content.onAppear { EcosystemSync.shared.enterReader(readerID) }
            .onDisappear { EcosystemSync.shared.leaveReader(readerID) }
    }
}

import SwiftUI
import YumeCore

/// The hub is a control surface for the existing transports, not a second sync engine.
@MainActor
struct EcosystemHubView: View {
    @ObservedObject private var sync = EcosystemSync.shared
    @ObservedObject private var connect = ConnectPublisher.shared
    @ObservedObject private var auth = AuthStore.shared
    #if os(iOS)
    @ObservedObject private var privacy = PrivacyStore.shared
    #endif
    @State private var now = Date()
    @State private var checking = false
    @State private var refreshing = false
    @State private var checkGeneration = UUID()
    @State private var checks: [HubFolderCheck]?
    @State private var checkedAt: Date?
    @State private var expandSync = false
    @State private var expandConnect = false
    @State private var expandManual = false

    private var syncStatus: HubChannelStatus {
        .resolve(configured: sync.enabled, enabled: sync.enabled, permitted: sync.readableScope,
                 busy: sync.busy, mediaActive: sync.mediaActive, failed: sync.hubFailed,
                 lastSuccess: sync.lastSuccess, now: now)
    }
    private var connectStatus: HubChannelStatus {
        .resolve(configured: connect.hasFolder, enabled: connect.enabled, permitted: connect.permitted,
                 busy: connect.busy, mediaActive: sync.mediaActive, failed: connect.hubFailed,
                 lastSuccess: connect.lastPublished, now: now)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            summary
            devices
            VStack(alignment: .leading, spacing: 12) {
                Text("Подключения").font(.headline).accessibilityAddTraits(.isHeader)
                DisclosureGroup(isExpanded: $expandSync) {
                    EcosystemSettingsPanel().padding(.top, 8)
                } label: { SwiftUI.Label("Настроить Yume Sync", systemImage: "arrow.triangle.2.circlepath") }
                Divider()
                DisclosureGroup(isExpanded: $expandConnect) {
                    ConnectSettingsPanel().padding(.top, 8)
                } label: { SwiftUI.Label("Настроить Yume Connect", systemImage: "link") }
                Divider()
                DisclosureGroup(isExpanded: $expandManual) {
                    ContinuitySettingsView().padding(.top, 8)
                } label: { SwiftUI.Label("Ручной обмен и папка Yume", systemImage: "folder") }
            }.hubCard()
            integrations
            diagnostics
        }
        .task {
            while !Task.isCancelled {
                now = Date()
                do { try await Task.sleep(nanoseconds: 30_000_000_000) } catch { return }
            }
        }
        .onChange(of: sync.enabled) { _ in invalidateChecks() }
        .onChange(of: connect.hasFolder) { _ in invalidateChecks() }
        .onChange(of: connect.enabled) { _ in invalidateChecks() }
        .onChange(of: connect.localFolder) { _ in invalidateChecks() }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Состояние экосистемы").font(.headline).accessibilityAddTraits(.isHeader)
            channel("Yume Sync", symbol: "arrow.triangle.2.circlepath", status: syncStatus,
                    detail: sync.enabled ? (sync.libraryEnabled ? "Прогресс и библиотека" : "Только прогресс") : "Общая личная папка",
                    last: sync.readableScope ? sync.lastSuccess : nil)
            Divider()
            channel("Yume Connect", symbol: "link", status: connectStatus,
                    detail: connect.localFolder ? "Локально, без обмена между устройствами" : "Ограниченная сводка для Нино",
                    last: connect.permitted ? connect.lastPublished : nil)
            if sync.mediaActive { Text("При открытом ридере или плеере обмен откладывается.").font(.caption).foregroundStyle(.secondary) }
            if sync.readableScope && sync.conflicts > 0 {
                Text("Конфликты при последнем обмене: \(sync.conflicts)").font(.subheadline)
            }
            if sync.readableScope && !sync.pendingDeletions.isEmpty {
                Button("Проверить удаления: \(sync.pendingDeletions.count)") { expandSync = true }
                    .buttonStyle(.bordered)
            }
            Button {
                guard !refreshing else { return }
                refreshing = true
                Task { @MainActor in
                    defer { refreshing = false }
                    if sync.readableScope { await sync.sync(force: true, requireActive: false) }
                    if connect.enabled { await connect.publishIfDue(allowData: sync.canPublishConnect, force: true) }
                }
            } label: { SwiftUI.Label("Обновить подключённые сервисы", systemImage: "arrow.clockwise") }
            .buttonStyle(.borderedProminent)
            .disabled(refreshing || checking || sync.busy || connect.busy || sync.mediaActive || (!sync.readableScope && !connect.enabled))
        }.hubCard()
    }

    private func channel(_ title: String, symbol: String, status: HubChannelStatus, detail: String, last: Date?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.secondary)
                .frame(width: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold))
                SwiftUI.Label(status.title, systemImage: statusSymbol(status)).font(.subheadline.weight(.medium))
                    .foregroundStyle(status == .failed || status == .cleanupRequired ? Color.orange : Color.primary)
                Text(detail).font(.caption).foregroundStyle(.secondary)
                if let last { Text("Успешная операция: " + last.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
        }.accessibilityElement(children: .combine)
    }

    private func statusSymbol(_ status: HubChannelStatus) -> String {
        switch status {
        case .disconnected: return "minus.circle"
        case .awaitingCheck, .stale: return "clock"
        case .working: return "arrow.triangle.2.circlepath"
        case .paused, .mediaDeferred: return "pause.circle"
        case .failed, .cleanupRequired: return "exclamationmark.triangle"
        case .ready: return "checkmark.circle"
        }
    }

    private var devices: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Устройства").font(.headline).accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: 10) {
                #if os(iOS)
                Image(systemName: "iphone")
                #else
                Image(systemName: "laptopcomputer")
                #endif
                VStack(alignment: .leading, spacing: 3) {
                    #if os(iOS)
                    Text("Этот iPhone").font(.subheadline.weight(.semibold))
                    #else
                    Text("Этот Mac").font(.subheadline.weight(.semibold))
                    #endif
                    if sync.readableScope, let id = sync.ownDeviceID {
                        Text("ID файла: " + String(id.uuidString.prefix(8))).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            if sync.readableScope, let scanned = sync.deviceScanAt {
                Divider()
                Text("Проверка общей папки: " + scanned.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
                if sync.deviceFiles.isEmpty {
                    Text("Файлы других устройств не обнаружены.").font(.subheadline)
                }
                ForEach(sync.deviceFiles) { device in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "doc.text").foregroundStyle(.secondary).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Устройство " + device.shortID).font(.subheadline.weight(.semibold))
                            Text("Записей прогресса: \(device.progressCount)" + (device.includesLibrary ? " · библиотека" : ""))
                                .font(.caption).foregroundStyle(.secondary)
                            Text("Дата файла: " + device.publishedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }.accessibilityElement(children: .combine)
                }
            } else {
                Text(sync.enabled ? "Список появится после успешной проверки общей папки." : "Подключите Yume Sync для просмотра файлов других устройств.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Это файлы издателей, а не статус онлайн. Имя и модель другого устройства неизвестны; файлы не удаляются из этого списка.")
                .font(.caption).foregroundStyle(.secondary)
        }.hubCard()
    }

    private var integrations: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Интеграции и уведомления").font(.headline).accessibilityAddTraits(.isHeader)
            SwiftUI.Label("Nino Desktop", systemImage: "heart").font(.subheadline.weight(.semibold))
            Text("Выбирает ту же папку Connect в собственных настройках. Реплики о новых главах управляются в Nino Desktop. Yume не получает подтверждение подключения.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            SwiftUI.Label("Telegram", systemImage: "paperplane").font(.subheadline.weight(.semibold))
            Text("Подготовлен отдельный адаптер Google Drive. Развёртывание и статус бота здесь не проверяются; нужен разрешённый доступ к личной папке.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            SwiftUI.Label("iCloud / CloudKit", systemImage: "icloud").font(.subheadline.weight(.semibold))
            Text("Можно выбрать приватную папку iCloud Drive. CloudKit не подключён; доставка в фоне и push не гарантируются.")
                .font(.caption).foregroundStyle(.secondary)
        }.hubCard()
    }

    private var diagnostics: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Диагностика доступа").font(.headline).accessibilityAddTraits(.isHeader)
            Text("Чтение выбранных папок без импорта и публикации. В папке приложения создаётся и удаляется только маленький тестовый файл. Успех чтения внешней папки не доказывает разрешение на запись или работу iCloud.")
                .font(.caption).foregroundStyle(.secondary)
            Button { check() } label: { SwiftUI.Label("Проверить доступ к папкам", systemImage: "checkmark.shield") }
                .buttonStyle(.bordered).disabled(refreshing || checking || sync.busy || connect.busy)
            if checking { ProgressView("Проверяем…") }
            if let checks, checks.count == 3, let checkedAt {
                Text("Проверено: " + checkedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                diagnosticRow("Yume Sync · другие файлы", result: sync.readableScope ? checks[0] : (sync.enabled ? .blocked : .notConfigured))
                diagnosticRow("Yume Connect", result: connect.permitted ? checks[1] : (connect.hasFolder ? .blocked : .notConfigured))
                diagnosticRow("Папка приложения", result: checks[2])
            }
            #if os(iOS)
            Text("Если системный выбор папки не работает после подписи IPA, используйте «На iPhone → Yume». Встроенная папка не требует внешней закладки. Причина ограничения подписи/File Provider требует проверки на устройстве.")
                .font(.caption).foregroundStyle(.secondary)
            #else
            Text("Локальная папка использует Documents/Yume-Exchange и Documents/Yume-Connect. macOS может отдельно запрашивать доступ к Documents.")
                .font(.caption).foregroundStyle(.secondary)
            #endif
        }.hubCard()
    }

    private func diagnosticRow(_ name: String, result: HubFolderCheck) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.subheadline.weight(.medium))
            Text(result.title).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func invalidateChecks() { checks = nil; checkedAt = nil; checkGeneration = UUID() }

    private func check() {
        guard !checking, !sync.busy, !connect.busy else { return }
        checking = true; invalidateChecks()
        let stamp = checkGeneration
        Task { @MainActor in
            defer { checking = false }
            let a = await sync.inspectFolder()
            let b = await connect.inspectFolder()
            let documents = BackupManager.autoURL.deletingLastPathComponent()
            let c = await Task.detached(priority: .utility) { () -> HubFolderCheck in
                do { try HubLocalFiles.probe(documents: documents); return .localWritable }
                catch { return .unavailable }
            }.value
            guard stamp == checkGeneration else { return }
            checks = [a,b,c]; checkedAt = Date()
        }
    }
}

private struct HubCardModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        content.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if opaque || contrast == .increased {
                    #if os(iOS)
                    RoundedRectangle(cornerRadius: 20).fill(Color(uiColor: .secondarySystemGroupedBackground))
                    #else
                    RoundedRectangle(cornerRadius: 20).fill(Color(nsColor: .windowBackgroundColor))
                    #endif
                } else {
                    RoundedRectangle(cornerRadius: 20).fill(.regularMaterial)
                }
            }
    }
}

extension View {
    func hubCard() -> some View { modifier(HubCardModifier()) }
}

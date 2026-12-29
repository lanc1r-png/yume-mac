import SwiftUI
import YumeCore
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

struct RootView: View {
    @AppStorage("set.platform") private var platform = "anime"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var router = AppRouter.shared
    @State private var newBadge = 0
    @State private var connectRequest: ContinuityRecord?
    @State private var showConnectResume = false
    @State private var showFound = false
    @State private var showDone = false
    @State private var foundText = ""
    @State private var restoringBackup = false

    @MainActor private func applyFound() async {
        guard !restoringBackup else { return }
        restoringBackup = true
        defer { restoringBackup = false }
        let result = await BackupManager.restoreAppFolderCopy()
        if result.count != nil {
            Haptics.success()
            showDone = true
        } else {
            AppRouter.shared.toast = "Копия не восстановлена. " + result.message
        }
    }

    var body: some View {
        MacShell(selection: $router.tab, platform: $platform, newBadge: newBadge)
        .overlay(alignment: .top) { RateLimitBanner() }
        .onOpenURL { url in
            if url.scheme == "yume-connect" {
                guard EcosystemSync.shared.canPublishConnect, let route = ConnectResumeRoute(url),
                      let record = ConnectPublisher.shared.resolve(route) else {
                    router.toast = "Позиция Connect недоступна на этом устройстве."
                    return
                }
                connectRequest = record
                showConnectResume = true
                return
            }
        }
        .confirmationDialog("Продолжить в Yume?", isPresented: $showConnectResume, titleVisibility: .visible, presenting: connectRequest) { record in
            Button("Продолжить") { EcosystemSync.shared.openConnect(record); connectRequest = nil }
            Button("Отмена", role: .cancel) { connectRequest = nil }
        } message: { record in
            Text(record.title + " · " + record.partLabel)
        }
        .onChange(of: platform, initial: true) { _, value in
            let normalized = MacNavigationPolicy.platform(value)
            if value != normalized.rawValue { platform = normalized.rawValue }
            newBadge = FavMetaStore.shared.totalNew(FavoritesStore.current.items)
        }
        .onChange(of: scenePhase) { _, phase in
            guard !MacLaunchSmoke.enabled, !BackupManager.didRestore, !BackupManager.isRestoring else { return }
            if phase != .active {
                ProgressStore.shared.flush()
                ReadPosStore.shared.flush()
                ActivityStore.shared.flush()
            }
            if phase == .background {
                Task.detached(priority: .utility) { BackupManager.writeAutoIfDue() }
            }
            if phase == .active { Task { await FavUpdater.refreshIfDue() } }
        }
        .task(id: scenePhase) {
            if scenePhase == .active && !MacLaunchSmoke.enabled { await EcosystemSync.shared.runActive() }
        }
        .task {
            if MacLaunchSmoke.enabled {
                await MacLaunchSmoke.probe(platform: platform, route: router.tab)
                return
            }
            _ = DownloadManager.shared // Restore local queue without auto-resuming interrupted jobs.
            // Give the first window time to render, then inspect the backup once
            // on a background worker; network refresh is independent of disk I/O.
            Task { await FavUpdater.refreshIfDue() }
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            if let d = await BackupManager.scanAtLaunch(), !Task.isCancelled {
                foundText = ruDate(d)
                showFound = true
            }
            newBadge = FavMetaStore.shared.totalNew(FavoritesStore.current.items)
        }
        .onReceive(FavMetaStore.shared.$items.debounce(for: .seconds(1), scheduler: RunLoop.main)) { _ in
            newBadge = FavMetaStore.shared.totalNew(FavoritesStore.current.items)
        }
        .alert("Найдена копия в папке приложения", isPresented: $showFound) {
            Button("Загрузить") { Task { await applyFound() } }
            Button("Оставить текущие данные", role: .cancel) { Task { await BackupManager.keepCurrentData() } }
        } message: {
            Text("Файл Yume-backup от \(foundText). Загрузить из него прогресс, избранное и настройки?")
        }
        .disabled(restoringBackup)
        .overlay {
            if restoringBackup {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Восстановление резервной копии…")
                    Text("Создаём контрольную копию и применяем данные.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .overlay {
            Color.clear.allowsHitTesting(false)
                .alert("Готово", isPresented: $showDone) {
                    Button("Закрыть приложение") { NSApp.terminate(nil) }
                } message: {
                    Text("Открой Yume заново, чтобы всё применилось.")
                }
        }
        .overlay(alignment: .top) {
            if let t = router.toast {
                Text(t)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .glassCapsule()
                    .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
                    .padding(.top, 8)
                    .transition(reduceMotion ? .identity : .move(edge: .top).combined(with: .opacity))
                    .task(id: t) {
                        try? await Task.sleep(nanoseconds: 1_800_000_000)
                        if router.toast == t { router.toast = nil }
                    }
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.8), value: router.toast)
        .macAppearance()
    }
}

@MainActor
final class SearchHistory: ObservableObject {
    static let shared = SearchHistory()
    @Published private(set) var items: [String] = []

    init() { items = UserDefaults.standard.stringArray(forKey: "search.history") ?? [] }

    func add(_ q: String) {
        let t = q.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        items.removeAll { $0.lowercased() == t.lowercased() }
        items.insert(t, at: 0)
        items = Array(items.prefix(8))
        UserDefaults.standard.set(items, forKey: "search.history")
    }

    func clear() {
        items = []
        UserDefaults.standard.removeObject(forKey: "search.history")
    }
}

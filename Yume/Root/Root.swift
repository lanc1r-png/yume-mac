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

struct RootView: View {
    @AppStorage("set.platform") private var platform = "anime"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var router = AppRouter.shared
    @State private var newBadge = 0
    @State private var showFound = false
    @State private var showDone = false
    @State private var foundText = ""

    @MainActor private func applyFound() {
        let r = BackupManager.readAppFolderCopy()
        if let d = r.0, BackupManager.restore(d) != nil {
            BackupManager.acceptExternal()
            Haptics.success()
            showDone = true
        } else {
            AppRouter.shared.toast = "Копия не восстановлена. Проверьте формат и свободное место."
        }
    }

    var body: some View {
        MacShell(selection: $router.tab, platform: $platform, newBadge: newBadge)
        .overlay(alignment: .top) { RateLimitBanner() }
        .onChange(of: platform, initial: true) { _, value in
            let normalized = MacNavigationPolicy.platform(value)
            if value != normalized.rawValue { platform = normalized.rawValue }
            newBadge = FavMetaStore.shared.totalNew(FavoritesStore.current.items)
        }
        .onChange(of: scenePhase) { _, phase in
            guard !MacLaunchSmoke.enabled, !BackupManager.didRestore else { return }
            if phase != .active {
                ProgressStore.shared.flush()
                ReadPosStore.shared.flush()
                ActivityStore.shared.flush()
            }
            if phase == .background {
                Task.detached(priority: .utility) { BackupManager.writeAutoIfDue() }
            }
            if phase == .active { Task { await FavUpdater.refreshIfDue() } }
            if phase == .active, let d = BackupManager.externalCopyDate() {
                foundText = ruDate(d)
                showFound = true
            }
        }
        .task {
            if MacLaunchSmoke.enabled {
                await MacLaunchSmoke.probe(platform: platform, route: router.tab)
                return
            }
            // Копия при запуске пишется в фоне: сборка и запись всего хранилища не задерживают первый экран.
            if let d = BackupManager.externalCopyDate() {
                foundText = ruDate(d)
                showFound = true
            } else {
                Task.detached(priority: .utility) { BackupManager.writeAutoIfDue() }
            }
            newBadge = FavMetaStore.shared.totalNew(FavoritesStore.current.items)
            await FavUpdater.refreshIfDue()
        }
        .onReceive(FavMetaStore.shared.$items.debounce(for: .seconds(1), scheduler: RunLoop.main)) { _ in
            newBadge = FavMetaStore.shared.totalNew(FavoritesStore.current.items)
        }
        .alert("Найдена копия в папке приложения", isPresented: $showFound) {
            Button("Загрузить") { applyFound() }
            Button("Не нужно", role: .cancel) { BackupManager.acceptExternal() }
        } message: {
            Text("Файл Yume-backup от \(foundText). Загрузить из него прогресс, избранное и настройки?")
        }
        .overlay {
            Color.clear.allowsHitTesting(false)
                .alert("Готово", isPresented: $showDone) {
                    Button("Закрыть приложение") { exit(0) }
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

import SwiftUI
import AppKit

@main
struct YumeApp: App {
    @NSApplicationDelegateAdaptor(YumeAppDelegate.self) private var appDelegate
    init() {
        MacNavigationPolicy.migratePlatform(in: .standard)
        _ = Theme.accent
    }

    var body: some Scene {
        WindowGroup("Yume") {
            RootView()
                .frame(minWidth: MacDesign.windowMinWidth, minHeight: MacDesign.windowMinHeight)
                .background(NativeWindowChrome())
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
            SidebarCommands()
            ToolbarCommands()
            YumeCommands()
        }

        SwiftUI.Settings {
            SettingsView()
                .frame(minWidth: 560, idealWidth: 680, minHeight: 480, idealHeight: 720)
                .macAppearance()
        }
    }
}

/// Пункты меню приложения и горячие клавиши.
struct YumeCommands: Commands {
    @AppStorage("set.platform") private var platform = "anime"

    var body: some Commands {
        CommandMenu("Разделы") {
            Button("Главная") { Task { @MainActor in AppRouter.shared.tab = 0 } }.keyboardShortcut("1", modifiers: .command)
            Button("Каталог") { Task { @MainActor in AppRouter.shared.tab = 1 } }.keyboardShortcut("2", modifiers: .command)
            Button("Избранное") { Task { @MainActor in AppRouter.shared.tab = 2 } }.keyboardShortcut("3", modifiers: .command)
            Button("Профиль") { Task { @MainActor in AppRouter.shared.tab = MacRoute.profile.rawValue } }.keyboardShortcut("4", modifiers: .command)
            Button("Скачанное") { Task { @MainActor in AppRouter.shared.tab = MacRoute.downloads.rawValue } }
                .keyboardShortcut("5", modifiers: .command)
                .disabled(!MacNavigationPolicy.platform(platform).supportsDownloads)
            Button("Коллекции") { Task { @MainActor in AppRouter.shared.tab = MacRoute.collections.rawValue } }.keyboardShortcut("6", modifiers: .command)
            Button("Статистика") { Task { @MainActor in AppRouter.shared.tab = MacRoute.statistics.rawValue } }.keyboardShortcut("7", modifiers: .command)
        }
        CommandMenu("Платформа") {
            ForEach(MacPlatform.allCases) { item in
                Button(item.title) { platform = item.rawValue }
                    .keyboardShortcut(KeyEquivalent(Character(String((MacPlatform.allCases.firstIndex(of: item) ?? 0) + 1))), modifiers: [.command, .option])
                    .disabled(platform == item.rawValue)
            }
        }
    }
}

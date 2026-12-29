import Foundation

@main
struct MacDesignPolicyTests {
    static func main() {
        precondition(MacNavigationPolicy.platform("kino") == .anime)
        precondition(MacNavigationPolicy.platform("unknown") == .anime)
        precondition(MacNavigationPolicy.platform(nil) == .anime)
        for platform in MacPlatform.allCases {
            precondition(MacNavigationPolicy.platform(platform.rawValue) == platform)
            precondition(MacNavigationPolicy.route(-1, platform: platform) == .home)
            precondition(MacNavigationPolicy.route(999, platform: platform) == .home)
            for route in MacRoute.allCases where route != .downloads {
                precondition(MacNavigationPolicy.route(route.rawValue, platform: platform) == route)
            }
            precondition(MacNavigationPolicy.route(5, platform: platform) ==
                         (platform.supportsDownloads ? .downloads : .home))
        }

        let suite = "Yume.MacDesignPolicyTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { fatalError("test suite") }
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("kino", forKey: "set.platform")
        defaults.set("keep", forKey: "kino.legacy.data")
        MacNavigationPolicy.migratePlatform(in: defaults)
        precondition(defaults.string(forKey: "set.platform") == "anime")
        precondition(defaults.string(forKey: "kino.legacy.data") == "keep")
        defaults.set("manga", forKey: "set.platform")
        MacNavigationPolicy.migratePlatform(in: defaults)
        precondition(defaults.string(forKey: "set.platform") == "manga")

        precondition(AccentContrast.normalized(" #a87aff ") == "A87AFF")
        precondition(AccentContrast.normalized("banana") == AccentContrast.defaultHex)
        precondition(AccentContrast.normalized("123") == AccentContrast.defaultHex)
        precondition(AccentContrast.usesDarkText("FFFFFF"))
        precondition(!AccentContrast.usesDarkText("000000"))
        for hex in ["A87AFF", "FF6FA8", "4F9DFF", "2EC4B6", "5BD16A", "FF9F43", "FF5A5F", "777777", "000000", "FFFFFF"] {
            let l = AccentContrast.luminance(hex)
            let ratio = AccentContrast.usesDarkText(hex) ? (l + 0.05) / 0.05 : 1.05 / (l + 0.05)
            precondition(ratio >= 4.5, "Accent contrast \(hex): \(ratio)")
        }
        let narrow = DesktopHomeLayout(viewport: 420)
        precondition(narrow.posterColumns == 2 && narrow.historyColumns == 1)
        precondition(!narrow.splitFeatured && !narrow.splitRankings)
        let wide = DesktopHomeLayout(viewport: 1080)
        precondition(wide.posterColumns == 6 && wide.historyColumns == 3)
        precondition(wide.splitFeatured && wide.splitRankings)
        precondition(narrow.discoveryColumns == 1 && wide.discoveryColumns == 2)
        precondition(DesktopHomeLayout(viewport: 690).discoveryColumns == 2)
        precondition(DesktopHomeLayout(viewport: 650).discoveryColumns == 1)
        let large = DesktopHomeLayout(viewport: 2560)
        precondition(large.pageWidth == 1320 && large.posterColumns == 7)
        precondition(DesktopHomeLayout(viewport: .nan).contentWidth > 0)
        for width in [1.0, 320, 420, 600, 800, 900, 1080, 1320, 2560] {
            let layout = DesktopHomeLayout(viewport: width)
            precondition(layout.posterWidth > 0)
            let total = layout.posterWidth * Double(layout.posterColumns)
                + DesktopHomeLayout.posterGap * Double(layout.posterColumns - 1)
            precondition(abs(total - layout.contentWidth) < 0.001)
        }
        precondition(DesktopHomeLayout.resumeFraction(completed: 15, total: 30) == 0.5)
        precondition(DesktopHomeLayout.resumeFraction(completed: 31, total: 30) == 1)
        precondition(DesktopHomeLayout.resumeFraction(completed: -.infinity, total: 30) == nil)
        precondition(DesktopHomeLayout.resumeFraction(completed: 1, total: 0) == nil)
        precondition(DesktopHomeLayout.displayPage(index: 0, count: 21) == 1)
        precondition(DesktopHomeLayout.displayPage(index: 21, count: 21) == 21)
        precondition(DesktopHomeLayout.displayPage(index: -1, count: 21) == 1)
        precondition(DesktopHomeLayout.displayPage(index: 0, count: 0) == nil)
        precondition(DesktopSettingsSection.matching("").count == DesktopSettingsSection.allCases.count)
        let hubNow = Date(timeIntervalSince1970: 1_800_000_000)
        precondition(HubChannelStatus.resolve(configured: true, enabled: true, permitted: true, busy: false, mediaActive: false, failed: false, lastSuccess: hubNow, now: hubNow) == .ready)
        precondition(HubChannelStatus.resolve(configured: true, enabled: true, permitted: true, busy: false, mediaActive: false, failed: true, lastSuccess: hubNow, now: hubNow) == .failed)
        precondition(HubChannelStatus.resolve(configured: true, enabled: true, permitted: true, busy: false, mediaActive: false, failed: false, lastSuccess: hubNow.addingTimeInterval(-901), now: hubNow) == .stale)
        precondition(DesktopSettingsSection.matching("Telegram") == [.ecosystem])
        precondition(DesktopSettingsSection.matching("Yume Sync") == [.ecosystem])
        precondition(DesktopSettingsSection.matching("МАНХВА") == [.manga])
        precondition(DesktopSettingsSection.matching("полноэкранный плеер") == [.playback])
        precondition(DesktopSettingsSection.matching("шрифт колонка") == [.novel])
        precondition(DesktopSettingsSection.matching("несуществующий раздел").isEmpty)
        precondition(!DesktopSettingsSection.usesSidebar(width: 559))
        precondition(DesktopSettingsSection.usesSidebar(width: 960))
        precondition(!DesktopSettingsSection.usesSidebar(width: .nan))
        print("Mac design policy tests passed")
    }
}

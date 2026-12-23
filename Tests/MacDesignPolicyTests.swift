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
        print("Mac design policy tests passed")
    }
}

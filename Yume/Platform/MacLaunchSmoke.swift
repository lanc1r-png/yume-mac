import Foundation
import AppKit
import CoreGraphics

/// Used only by the isolated macOS CI runner. Exercises the real RootView
/// without account refresh or automatic backup; never activated in normal launches.
enum MacLaunchSmoke {
    static var enabled: Bool { ProcessInfo.processInfo.environment["YUME_CI_SMOKE"] == "1" }

    static var settingsSection: DesktopSettingsSection? {
        guard enabled, let section = UserDefaults.standard.string(forKey: "debug.settings.section") else { return nil }
        return DesktopSettingsSection(rawValue: section)
    }

    private static func mark(_ message: String) {
        FileHandle.standardOutput.write(Data((message + "\n").utf8))
    }

    @MainActor static func markSettings(_ section: DesktopSettingsSection) {
        guard enabled else { return }
        mark("YUME_QA_SETTINGS section=\(section.rawValue)")
    }

    /// Synthetic tall artwork, no network or user media.
    @MainActor private static func verifyStripDecode() -> Bool {
        let width = 64, height = 20_000
        guard let context = CGContext(data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.setFillColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        guard let fixture = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: fixture).representation(using: .png, properties: [:]),
              let decoded = ImageLoader.decodeStrip(data)?.cgImage else { return false }
        return decoded.width == width && decoded.height == height
    }

    @MainActor static func probe(platform: String, route: Int) async {
        guard enabled else { return }
        do { try await Task.sleep(nanoseconds: 2_500_000_000) } catch { return }
        // RootView's task has started, and its main actor is responsive.
        let windows = NSApp.windows.filter { $0.isVisible && !$0.isSheet && $0.contentViewController != nil }
        let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let hasNativeChrome = windows.contains { w in
            w.styleMask.contains([.titled, .closable, .miniaturizable, .resizable]) &&
            buttons.allSatisfy { w.standardWindowButton($0)?.isHidden == false }
        }
        let message: String
        if hasNativeChrome {
            message = "YUME_QA_READY platform=\(platform) route=\(route)\n"
        } else {
            message = windows.isEmpty ? "YUME_QA_NO_VISIBLE_WINDOW\n" : "YUME_QA_MISSING_WINDOW_CHROME\n"
        }
        FileHandle.standardOutput.write(Data(message.utf8))
        if settingsSection == .manga {
            mark(verifyStripDecode() ? "YUME_QA_STRIP_QUALITY_OK" : "YUME_QA_STRIP_QUALITY_FAIL")
        }
        if settingsSection == .playback {
            mark(verifyDesktopPlayerChrome() ? "YUME_QA_PLAYER_CHROME_OK" : "YUME_QA_PLAYER_CHROME_FAIL")
        }
        do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
        NSApp.terminate(nil)
    }
}

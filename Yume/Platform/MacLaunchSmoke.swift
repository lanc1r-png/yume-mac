import Foundation
import AppKit

/// Used only by the isolated macOS CI runner. Exercises the real RootView
/// without account refresh or automatic backup; never activated in normal launches.
enum MacLaunchSmoke {
    static var enabled: Bool { ProcessInfo.processInfo.environment["YUME_CI_SMOKE"] == "1" }

    @MainActor static func probe(platform: String, route: Int) async {
        guard enabled else { return }
        do { try await Task.sleep(nanoseconds: 2_500_000_000) } catch { return }
        // RootView's task has started, and its main actor is responsive.
        let hasWindow = NSApp.windows.contains { $0.isVisible && $0.contentViewController != nil }
        let message = hasWindow ? "YUME_QA_READY platform=\(platform) route=\(route)\n" : "YUME_QA_NO_VISIBLE_WINDOW\n"
        FileHandle.standardOutput.write(Data(message.utf8))
        do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
        NSApp.terminate(nil)
    }
}

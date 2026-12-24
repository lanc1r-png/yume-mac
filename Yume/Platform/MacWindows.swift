import SwiftUI
import AppKit

/// Закрытие отдельного окна (плеер, читалка), в которое хостится экран.
struct HostDismiss {
    var close: () -> Void = {}
    func callAsFunction() { close() }
}

private struct HostDismissKey: EnvironmentKey { static let defaultValue = HostDismiss() }

extension EnvironmentValues {
    var hostDismiss: HostDismiss {
        get { self[HostDismissKey.self] }
        set { self[HostDismissKey.self] = newValue }
    }
}

/// Обычное окно macOS с SwiftUI-содержимым.
@MainActor
final class HostWindow: NSObject, NSWindowDelegate {
    private static var alive: [ObjectIdentifier: HostWindow] = [:]

    let window: NSWindow
    var onClose: (() -> Void)?
    var hideChromeInFullscreen = false
    private var closed = false

    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposed: NSApplication.PresentationOptions)
        -> NSApplication.PresentationOptions {
        hideChromeInFullscreen ? [.fullScreen, .hideDock, .hideMenuBar] : proposed
    }

    init<V: View>(title: String, size: CGSize, frameName: String?, content: V) {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.title = title
        let visible = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame
        let minSize = NSSize(width: min(720, visible?.width ?? 720), height: min(480, max(240, (visible?.height ?? 540) - 60)))
        w.contentMinSize = minSize
        w.collectionBehavior.insert(.fullScreenPrimary)
        window = w
        super.init()
        let root = AnyView(
            content
                .environment(\.hostDismiss, HostDismiss { [weak self] in self?.close() })
                .macAppearance()
        )
        let hc = NSHostingController(rootView: root)
        hc.sizingOptions = []
        w.contentViewController = hc
        let fitting = CGSize(width: min(size.width, max(minSize.width, (visible?.width ?? size.width) - 40)),
                             height: min(size.height, max(minSize.height, (visible?.height ?? size.height) - 60)))
        w.setContentSize(fitting)
        w.center()
        if let frameName {
            let name = "Yume.RC2." + frameName
            if !w.setFrameUsingName(name) { w.center() }
            let frame = w.frame
            // Restore on the display where most of the window was located.
            // If that display disconnected, keep the titlebar reachable.
            let screen = NSScreen.screens.max { lhs, rhs in
                let l = lhs.visibleFrame.intersection(frame)
                let r = rhs.visibleFrame.intersection(frame)
                return (l.isNull ? 0 : l.width * l.height) < (r.isNull ? 0 : r.width * r.height)
            }
            if let screen, !screen.visibleFrame.intersection(frame).isNull {
                let area = screen.visibleFrame
                let width = min(frame.width, area.width)
                let height = min(frame.height, area.height)
                let adjusted = NSRect(x: min(max(frame.minX, area.minX), area.maxX - width),
                                      y: min(max(frame.minY, area.minY), area.maxY - height),
                                      width: width, height: height)
                if adjusted != frame { w.setFrame(adjusted, display: false) }
            } else {
                w.setContentSize(fitting)
                w.center()
            }
            w.setFrameAutosaveName(name)
        }
        w.delegate = self
        NativeWindowChrome.restore(w)
        Self.alive[ObjectIdentifier(self)] = self
        w.makeKeyAndOrderFront(nil)
    }

    func close() {
        guard !closed else { return }
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard !closed else { return }
        closed = true
        window.contentViewController = nil
        let cb = onClose
        onClose = nil
        Self.alive[ObjectIdentifier(self)] = nil
        cb?()
    }

    static func closeAll() {
        for h in Array(alive.values) { h.close() }
    }
}

struct WindowPresenter<C: View>: ViewModifier {
    @Binding var isPresented: Bool
    var onDismiss: (() -> Void)?
    var size: CGSize
    var frameName: String?
    @ViewBuilder var content: () -> C
    @State private var host: HostWindow?

    func body(content c: Content) -> some View {
        c.onChange(of: isPresented) { _, now in
            if now { open() } else { host?.close() }
        }
        .onAppear { if isPresented { open() } }
    }

    private func open() {
        guard host == nil else { return }
        let h = HostWindow(title: "Yume", size: size, frameName: frameName, content: content())
        h.onClose = {
            host = nil
            if isPresented { isPresented = false }
            onDismiss?()
        }
        host = h
    }
}

struct ItemWindowPresenter<I: Identifiable, C: View>: ViewModifier {
    @Binding var item: I?
    var onDismiss: (() -> Void)?
    var size: CGSize
    var frameName: String?
    @ViewBuilder var content: (I) -> C
    @State private var host: HostWindow?

    func body(content c: Content) -> some View {
        c.onChange(of: item?.id) { _, now in
            if now != nil { open() } else { host?.close() }
        }
        .onAppear { if item != nil { open() } }
    }

    private func open() {
        guard host == nil, let i = item else { return }
        let h = HostWindow(title: "Yume", size: size, frameName: frameName, content: content(i))
        h.onClose = {
            host = nil
            if item != nil { item = nil }
            onDismiss?()
        }
        host = h
    }
}

extension View {
    func hostWindow<C: View>(isPresented: Binding<Bool>, size: CGSize = CGSize(width: 1280, height: 800),
                             frameName: String? = nil, onDismiss: (() -> Void)? = nil,
                             @ViewBuilder content: @escaping () -> C) -> some View {
        modifier(WindowPresenter(isPresented: isPresented, onDismiss: onDismiss, size: size, frameName: frameName, content: content))
    }

    func hostWindow<I: Identifiable, C: View>(item: Binding<I?>, size: CGSize = CGSize(width: 1280, height: 800),
                                              frameName: String? = nil, onDismiss: (() -> Void)? = nil,
                                              @ViewBuilder content: @escaping (I) -> C) -> some View {
        modifier(ItemWindowPresenter(item: item, onDismiss: onDismiss, size: size, frameName: frameName, content: content))
    }
}

extension Notification.Name {
    static let yumeWillQuit = Notification.Name("yume.willQuit")
}

/// Корректный выход: закрыть окна, остановить фон, подстраховаться от зависания.
final class YumeAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A checkpoint/import may be in flight on the background worker.
        if BackupManager.isRestoring { return .terminateCancel }
        // Do not overwrite restored defaults with model state from before the import.
        if BackupManager.didRestore {
            UserDefaults.standard.synchronize()
            return .terminateNow
        }
        NotificationCenter.default.post(name: .yumeWillQuit, object: nil)
        HostWindow.closeAll()
        MainActor.assumeIsolated {
            ProgressStore.shared.flush()
            ReadPosStore.shared.flush()
            ActivityStore.shared.flush()
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        UserDefaults.standard.synchronize()
    }
}

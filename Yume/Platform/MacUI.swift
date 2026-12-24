import SwiftUI
import AppKit

/// Размеры и константы, зависящие от платформы.
enum Metrics {
    static let actionWidth: CGFloat = 380
    static let actionHeight: CGFloat = 46
    static let contentWidth: CGFloat = 1100
}

/// Невидимая кнопка, которая даёт горячую клавишу (стрелки, пробел, Esc).
struct KeyShortcut: View {
    let key: KeyEquivalent
    var modifiers: EventModifiers = []
    let action: () -> Void

    init(_ key: KeyEquivalent, _ modifiers: EventModifiers = [], action: @escaping () -> Void) {
        self.key = key
        self.modifiers = modifiers
        self.action = action
    }

    @Environment(\.isEnabled) private var isEnabled

    private static let codes: [KeyEquivalent: UInt16] = [
        .space: 49, .leftArrow: 123, .rightArrow: 124, .upArrow: 126, .downArrow: 125, .escape: 53, .return: 36, .pageUp: 116, .pageDown: 121, .home: 115, .end: 119
    ]

    var body: some View {
        // Клавиши без модификаторов ловим по коду и пропускаем, пока курсор в поле ввода (комментарии, поиск).
        if (modifiers.isEmpty || modifiers == .shift), let code = Self.codes[key] {
            KeyCodeShortcut(keyCode: code, enabled: isEnabled, shift: modifiers == .shift, action: action)
                .frame(width: 0, height: 0)
        } else {
            Button("", action: action)
                .keyboardShortcut(key, modifiers: modifiers)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }
}

/// Открытые экраны: ограничивают ширину контента по центру и дают ⌘[ как «Назад».
struct MacPushed: ViewModifier {
    var width: CGFloat
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: width)
            .frame(maxWidth: .infinity)
            .background(AppBackground())
            .background(KeyShortcut("[", .command) { dismiss() })
    }
}

/// Native sheets have no traffic lights by design. Their close action lives
/// in the content, not in a NavigationStack toolbar that macOS may omit.
enum MacSheetSize {
    case compact, editor, standard, wide

    var preferred: CGSize {
        switch self {
        case .compact: return CGSize(width: 460, height: 260)
        case .editor: return CGSize(width: 560, height: 360)
        case .standard: return CGSize(width: 620, height: 660)
        case .wide: return CGSize(width: 880, height: 660)
        }
    }

    @MainActor var fitted: CGSize {
        let p = preferred
        let available = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame.size ?? p
        return CGSize(width: min(p.width, max(320, available.width - 80)),
                      height: min(p.height, max(240, available.height - 100)))
    }
}

struct MacDialogHeader: View {
    let title: String
    var closeLabel: String = "Закрыть"
    var onClose: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(title).font(.headline).lineLimit(2)
                Spacer(minLength: 8)
                if let onClose {
                    Button(closeLabel, action: onClose)
                        .macDialogCancel(action: onClose)
                        .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            Divider()
        }
        .background(.regularMaterial)
    }
}

/// Command-W closes only this attached sheet, using the same cancel action
/// as its visible button. It must not reach the parent player or reader.
private struct SheetCloseShortcut: NSViewRepresentable {
    let enabled: Bool
    let action: () -> Void

    final class Probe: NSView {
        var enabled = true
        var action: () -> Void = {}
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window?.isSheet == true else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.window, self.window?.isSheet == true,
                      event.keyCode == 13,
                      event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command else { return event }
                if self.enabled { self.action() }
                return nil
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }

    func makeNSView(context: Context) -> Probe {
        let p = Probe(); p.enabled = enabled; p.action = action
        return p
    }
    func updateNSView(_ p: Probe, context: Context) { p.enabled = enabled; p.action = action }
}

extension View {
    func macDialogCancel(enabled: Bool = true, action: @escaping () -> Void) -> some View {
        keyboardShortcut(.cancelAction)
            .background(SheetCloseShortcut(enabled: enabled, action: action).frame(width: 0, height: 0))
    }
}

/// A real, permanently visible action row, outside the scrolling editor.
struct MacDialogFooter<Actions: View>: View {
    @ViewBuilder var actions: () -> Actions
    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) { actions() }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
        }
        .background(.regularMaterial)
    }
}

private struct MacSheetChrome<Content: View>: View {
    let title: String
    let size: MacSheetSize
    let showsClose: Bool
    let closeLabel: String
    @ViewBuilder var content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let fitted = size.fitted
        VStack(spacing: 0) {
            if showsClose {
                MacDialogHeader(title: title, closeLabel: closeLabel, onClose: { dismiss() })
            }
            content().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: fitted.width, height: fitted.height)
    }
}

extension View {
    func macPushed(_ width: CGFloat = Metrics.contentWidth) -> some View { modifier(MacPushed(width: width)) }

    func macSheet<C: View>(isPresented: Binding<Bool>, title: String = "Yume",
                           size: MacSheetSize = .standard, showsClose: Bool = true,
                           closeLabel: String = "Закрыть", onDismiss: (() -> Void)? = nil,
                           @ViewBuilder content: @escaping () -> C) -> some View {
        sheet(isPresented: isPresented, onDismiss: onDismiss) {
            MacSheetChrome(title: title, size: size, showsClose: showsClose, closeLabel: closeLabel, content: content)
        }
    }

    func macSheet<I: Identifiable, C: View>(item: Binding<I?>, title: String = "Yume",
                                            size: MacSheetSize = .standard, showsClose: Bool = true,
                                            closeLabel: String = "Закрыть", onDismiss: (() -> Void)? = nil,
                                            @ViewBuilder content: @escaping (I) -> C) -> some View {
        sheet(item: item, onDismiss: onDismiss) { i in
            MacSheetChrome(title: title, size: size, showsClose: showsClose, closeLabel: closeLabel) { content(i) }
        }
    }
}

/// Адаптивная сетка: в широком окне несколько колонок.
struct AdaptiveList<Content: View>: View {
    var minWidth: CGFloat = 340
    @ViewBuilder var content: () -> Content
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minWidth), spacing: 10, alignment: .top)], spacing: 10) {
            content()
        }
    }
}

/// Only used on the main WindowGroup; never modifies attached sheets or
/// a fullscreen window. Keep actual AppKit titlebar controls, not imitations.
struct NativeWindowChrome: NSViewRepresentable {
    @MainActor static func restore(_ window: NSWindow) {
        guard !window.isSheet, !window.styleMask.contains(.fullScreen) else { return }
        let required: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        if !window.styleMask.contains(required) { window.styleMask.formUnion(required) }
        if window.titleVisibility != .visible { window.titleVisibility = .visible }
        if window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = false }
        if let toolbar = window.toolbar, !toolbar.isVisible { toolbar.isVisible = true }
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            if let control = window.standardWindowButton(button), control.isHidden { control.isHidden = false }
        }
    }

    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            refresh()
        }
        func refresh() {
            DispatchQueue.main.async { [weak self] in
                guard let window = self?.window else { return }
                NativeWindowChrome.restore(window)
            }
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ nsView: Probe, context: Context) { nsView.refresh() }
}

/// The reader has ordinary native chrome in windowed mode and a clean
/// fullscreen presentation. Do not extend SwiftUI content under traffic lights.
struct FullBleedWindow: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let w = self?.window, let host = w.delegate as? HostWindow else { return }
                host.hideChromeInFullscreen = true
                w.backgroundColor = .black
            }
        }
    }
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ nsView: Probe, context: Context) {}
}

enum MacFullscreen {
    @MainActor static func toggle() { NSApp.keyWindow?.toggleFullScreen(nil) }
    @MainActor static var isOn: Bool { NSApp.keyWindow?.styleMask.contains(.fullScreen) ?? false }
}

/// Горячая клавиша по коду кнопки: работает в любой раскладке (русской тоже).
struct KeyCodeShortcut: NSViewRepresentable {
    let keyCode: UInt16
    var enabled = true
    var shift = false
    let action: () -> Void

    final class Probe: NSView {
        var keyCode: UInt16 = 0
        var enabled = true
        var shift = false
        var action: () -> Void = {}
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, self.enabled, e.window === self.window, e.keyCode == self.keyCode,
                      e.modifierFlags.intersection([.command, .control, .option, .shift]) == (self.shift ? .shift : []) else { return e }
                if let editor = e.window?.firstResponder as? NSTextView,
                   editor.isEditable || editor.selectedRange().length > 0 { return e }
                self.action()
                return nil
            }
        }

        deinit { if let m = monitor { NSEvent.removeMonitor(m) } }
    }

    func makeNSView(context: Context) -> Probe {
        let p = Probe()
        p.keyCode = keyCode; p.enabled = enabled; p.shift = shift; p.action = action
        return p
    }

    func updateNSView(_ p: Probe, context: Context) {
        p.keyCode = keyCode; p.enabled = enabled; p.shift = shift; p.action = action
    }
}

import SwiftUI
import AppKit
import CoreGraphics

/// A full-window workspace, not a series of per-page modal sheets.
/// The original reader stays underneath and receives the source page position.
struct DesktopReaderVision: View {
    let pages: [MangaPage]
    let onPage: (Int) -> Void
    let onClose: () -> Void
    let onExport: (Int) -> Void
    let exporting: Bool
    let keyboardEnabled: Bool
    @State private var mode: DesktopVisionMode
    @State private var cursor: ReaderVisionPageCursor
    @State private var rtl: Bool
    @State private var result: DesktopVisionPage?
    @State private var regions: [CGRect] = []
    @State private var corrections: [Int: [CGRect]] = [:]
    @State private var selectedPanel: Int?
    @State private var selectedBubble: CGRect?
    @State private var focus = CGPoint(x: 0.5, y: 0.5)
    @State private var zoom: Double = 2.5
    @State private var editing = false
    @State private var loadLastPanel = false
    @State private var loading = true
    @State private var failure: String?
    @State private var bubbleTask: Task<Void, Never>?
    @State private var bubbleRevision = UUID()

    init(pages: [MangaPage], start: Int, mode: DesktopVisionMode, rtl: Bool, exporting: Bool,
         keyboardEnabled: Bool, onPage: @escaping (Int) -> Void,
         onClose: @escaping () -> Void, onExport: @escaping (Int) -> Void) {
        self.pages = pages
        self.onPage = onPage
        self.onClose = onClose
        self.onExport = onExport
        self.exporting = exporting
        self.keyboardEnabled = keyboardEnabled
        _cursor = State(initialValue: ReaderVisionPageCursor(start: start, count: pages.count))
        _mode = State(initialValue: mode)
        _rtl = State(initialValue: rtl)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.55)
            if let result {
                GeometryReader { geo in
                    let wide = geo.size.width >= 780
                    if wide {
                        HStack(spacing: 1) {
                            canvas(result)
                                .frame(width: geo.size.width * 0.52)
                            preview(result)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else {
                        VStack(spacing: 1) {
                            canvas(result)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            preview(result)
                                .frame(height: max(120, geo.size.height * 0.38))
                        }
                    }
                }
            } else if let failure {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle").font(.title2)
                    Text(failure).multilineTextAlignment(.center)
                    Button("Повторить") { cursor.retry() }
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(mode == .magnifier ? "Загрузка изображения…" : "Локальный анализ страницы…")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(red: 0.07, green: 0.07, blue: 0.08))
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .task(id: cursor.revision) { await load() }
        .onChange(of: mode) { _, _ in
            editing = false
            loadLastPanel = false
            resetPage()
            cursor.retry()
        }
        .onChange(of: rtl) { _, direction in
            regions = ReaderVisionPolicy.ordered(regions, rtl: direction)
            corrections = corrections.mapValues { ReaderVisionPolicy.ordered($0, rtl: direction) }
            selectedPanel = regions.isEmpty ? nil : 0
            // If detection is running, the next result must use the new direction.
            if loading { cursor.retry() }
        }
        .background {
            ZStack {
                KeyShortcut(.leftArrow) { step(-1) }
                KeyShortcut(.rightArrow) { step(1) }
                KeyShortcut(.space) { step(1) }
                KeyShortcut(.space, .shift) { step(-1) }
                KeyShortcut(.pageUp) { movePage(-1) }
                KeyShortcut(.pageDown) { movePage(1) }
                KeyShortcut(.escape) { onClose() }
            }
            .disabled(!keyboardEnabled)
        }
        .onDisappear { bubbleTask?.cancel() }
    }

    private var header: some View {
        VStack(spacing: 9) {
            HStack(spacing: 12) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 38, height: 38)
                        .liquidGlass(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Вернуться к чтению")
                .help("Вернуться к чтению (Esc)")
                Picker("Режим Vision", selection: $mode) {
                    ForEach(DesktopVisionMode.allCases) { mode in
                        Label(mode.title, systemImage: mode.symbol).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 620)
                Spacer(minLength: 0)
                Button {
                    onExport(cursor.index)
                } label: {
                    if exporting { ProgressView().controlSize(.small).frame(width: 34, height: 34) }
                    else { Image(systemName: "arrow.down.to.line").frame(width: 34, height: 34) }
                }
                .buttonStyle(.plain)
                .disabled(exporting)
                .help("Сохранить оригинал страницы")
                .accessibilityLabel("Сохранить оригинал страницы")
            }
            HStack(spacing: 10) {
                Button { movePage(-1) } label: { Image(systemName: "chevron.left").frame(width: 30, height: 30) }
                    .disabled(!cursor.canMove(-1)).help("Предыдущая страница (Page Up)")
                Text("Страница \(cursor.index + 1)/\(pages.count)")
                    .font(.callout.monospacedDigit())
                    .accessibilityLabel("Страница \(cursor.index + 1) из \(pages.count)")
                Button { movePage(1) } label: { Image(systemName: "chevron.right").frame(width: 30, height: 30) }
                    .disabled(!cursor.canMove(1)).help("Следующая страница (Page Down)")
                Spacer(minLength: 0)
                if mode == .magnifier {
                    Text("Масштаб").font(.caption).foregroundStyle(.secondary)
                    Slider(value: $zoom, in: 1.5...5, step: 0.25).frame(maxWidth: 140)
                    Text(String(format: "%.2g×", zoom)).font(.caption.monospacedDigit())
                } else {
                    if mode == .panels {
                        Toggle("Справа налево", isOn: $rtl).toggleStyle(.switch).controlSize(.small)
                    }
                    Toggle("Ручная область", isOn: $editing).toggleStyle(.button)
                        .disabled(loading || result == nil)
                        .help("Перетащите мышь по изображению, чтобы выделить нужную область")
                }
            }
            .controlSize(.regular)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func canvas(_ result: DesktopVisionPage) -> some View {
        DesktopVisionCanvas(image: result.image, panels: mode == .panels ? regions : [],
                            selectedPanel: mode == .panels ? selectedPanel : nil,
                            bubble: mode == .bubbles ? selectedBubble : nil,
                            magnifying: mode == .magnifier, editing: editing && mode != .magnifier,
                            focus: $focus, onClick: selectPoint, onManual: manualRegion)
            .id(cursor.revision)
            .background(Color.black)
            .accessibilityLabel("Исходное изображение, страница \(cursor.index + 1)")
    }

    private func preview(_ result: DesktopVisionPage) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                if mode == .panels {
                    Button { step(-1) } label: { Image(systemName: "arrow.left").frame(width: 30, height: 30) }
                        .disabled(!canStep(-1)).help("Предыдущий кадр (←)")
                    Text(selectedPanel.map { "Кадр \($0 + 1)/\(regions.count)" } ?? "Кадр не выбран")
                        .font(.callout.monospacedDigit())
                    Button { step(1) } label: { Image(systemName: "arrow.right").frame(width: 30, height: 30) }
                        .disabled(!canStep(1)).help("Следующий кадр (→)")
                } else {
                    Text(mode == .magnifier ? "Фрагмент под курсором" : "Выбранный баббл")
                        .font(.callout.weight(.semibold))
                }
                Spacer(minLength: 0)
                if mode == .bubbles, selectedBubble != nil {
                    Button { bubbleTask?.cancel(); bubbleRevision = UUID(); selectedBubble = nil } label: {
                        Image(systemName: "xmark.circle")
                    }.help("Убрать выделение")
                }
            }
            .padding(.horizontal, 8)
            if mode == .magnifier {
                lens(result.image)
            } else if let crop = selectedCrop(result.image) {
                Image(decorative: crop, scale: 1)
                    .resizable().interpolation(.high).scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel(mode == .panels ? "Увеличенный кадр" : "Увеличенный баббл")
            } else {
                VStack(spacing: 8) {
                    Image(systemName: mode.symbol).font(.system(size: 27)).foregroundStyle(.secondary)
                    Text(mode == .bubbles ? "Нажмите на баббл слева" : "Выберите или выделите кадр")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if mode == .panels, editing {
                HStack {
                    Button("Удалить кадр", role: .destructive) { deletePanel() }.disabled(selectedPanel == nil)
                    Button("Объединить со следующим") { mergePanel() }.disabled(!canMerge)
                    Button("Сбросить") { resetRegions(result) }
                }
                .controlSize(.small)
            }
            if result.fallback && mode != .magnifier {
                Text(mode == .panels ? "Распознавание неуверенное. Можно исправить области вручную." : "Контур не определён — нажмите на нужную область или выделите её мышью.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !result.detailed {
                Text("Используется изображение из кэша; оригинал недоступен.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.10, green: 0.10, blue: 0.12))
    }

    private func lens(_ image: CGImage) -> some View {
        GeometryReader { geo in
            let base = DesktopVisionGeometry.displayedSize(
                image: CGSize(width: CGFloat(image.width), height: CGFloat(image.height)),
                viewport: geo.size)
            let size = CGSize(width: base.width * CGFloat(zoom), height: base.height * CGFloat(zoom))
            let center = DesktopVisionGeometry.lensCenter(point: focus, image: size, viewport: geo.size)
            ZStack {
                Color.black
                Image(decorative: image, scale: 1)
                    .resizable().interpolation(.high)
                    .frame(width: size.width, height: size.height)
                    .position(center)
            }
            .clipped()
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel("Увеличение под курсором")
    }

    private func selectedCrop(_ image: CGImage) -> CGImage? {
        let region: CGRect?
        if mode == .panels {
            region = selectedPanel.flatMap { regions.indices.contains($0) ? regions[$0] : nil }
        } else { region = selectedBubble }
        guard let region,
              let crop = DesktopVisionGeometry.pixelCrop(region, width: image.width, height: image.height) else { return nil }
        return image.cropping(to: crop)
    }

    private func canStep(_ delta: Int) -> Bool {
        if mode != .panels { return cursor.canMove(delta) }
        guard !loading else { return false }
        return ReaderVisionPolicy.panelNavigation(page: cursor.index, pageCount: pages.count,
                                                   selected: selectedPanel, regionCount: regions.count, delta: delta) != nil
    }

    private func step(_ delta: Int) {
        if mode != .panels { movePage(delta); return }
        guard !loading, let target = ReaderVisionPolicy.panelNavigation(page: cursor.index, pageCount: pages.count,
                                           selected: selectedPanel, regionCount: regions.count, delta: delta) else { return }
        switch target {
        case .region(let i): selectedPanel = i
        case .page(let i): movePage(i - cursor.index, lastPanel: delta < 0)
        }
    }

    private func movePage(_ delta: Int, lastPanel: Bool = false) {
        guard cursor.move(delta) else { return }
        loadLastPanel = lastPanel
        resetPage()
        onPage(cursor.index)
    }

    private func resetPage() {
        bubbleTask?.cancel()
        bubbleRevision = UUID()
        selectedBubble = nil
        selectedPanel = nil
        result = nil
        regions = []
        failure = nil
        loading = true
        focus = CGPoint(x: 0.5, y: 0.5)
    }

    private func load() async {
        let revision = cursor.revision
        let requestedMode = mode
        let requestedRTL = rtl
        let index = cursor.index
        guard pages.indices.contains(index) else { return }
        loading = true
        failure = nil
        do {
            let item = try await DesktopVisionImages.load(pages[index], mode: requestedMode, rtl: requestedRTL)
            guard !Task.isCancelled, cursor.accepts(revision), mode == requestedMode, rtl == requestedRTL else { return }
            result = item
            regions = requestedMode == .panels ? (corrections[index] ?? item.regions) : item.regions
            if requestedMode == .panels {
                selectedPanel = regions.isEmpty ? nil : (loadLastPanel ? regions.count - 1 : 0)
            }
            loadLastPanel = false
            loading = false
        } catch {
            guard !Task.isCancelled, cursor.accepts(revision), mode == requestedMode else { return }
            failure = error.localizedDescription
            loading = false
        }
    }

    private func selectPoint(_ point: CGPoint) {
        guard let result, !loading else { return }
        switch mode {
        case .magnifier: focus = point
        case .panels: if let i = ReaderVisionPolicy.hit(regions, at: point) { selectedPanel = i }
        case .bubbles:
            bubbleTask?.cancel()
            let revision = UUID()
            bubbleRevision = revision
            let pageRevision = cursor.revision
            bubbleTask = Task {
                let box = await DesktopVisionImages.bubble(at: point, page: result)
                guard !Task.isCancelled, bubbleRevision == revision, cursor.accepts(pageRevision), mode == .bubbles else { return }
                selectedBubble = box
            }
        }
    }

    private func manualRegion(_ box: CGRect) {
        if mode == .bubbles {
            bubbleTask?.cancel(); bubbleRevision = UUID(); selectedBubble = box
        } else if mode == .panels, regions.count < 64 {
            regions.append(box)
            regions = ReaderVisionPolicy.ordered(regions, rtl: rtl)
            selectedPanel = regions.firstIndex(of: box)
            corrections[cursor.index] = regions
        }
    }

    private func deletePanel() {
        guard let i = selectedPanel, regions.indices.contains(i) else { return }
        regions.remove(at: i)
        corrections[cursor.index] = regions
        selectedPanel = regions.isEmpty ? nil : min(i, regions.count - 1)
    }

    private var canMerge: Bool {
        guard let i = selectedPanel, regions.indices.contains(i), regions.indices.contains(i + 1) else { return false }
        return ReaderVisionPolicy.merged(regions[i], regions[i + 1]) != nil
    }

    private func mergePanel() {
        guard let i = selectedPanel, canMerge, let box = ReaderVisionPolicy.merged(regions[i], regions[i + 1]) else { return }
        regions.remove(at: i + 1)
        regions[i] = box
        regions = ReaderVisionPolicy.ordered(regions, rtl: rtl)
        selectedPanel = regions.firstIndex(of: box)
        corrections[cursor.index] = regions
    }

    private func resetRegions(_ item: DesktopVisionPage) {
        corrections[cursor.index] = nil
        regions = ReaderVisionPolicy.ordered(item.regions, rtl: rtl)
        selectedPanel = regions.isEmpty ? nil : 0
    }
}

/// A real scroll view for tall pages. Hover coordinates are translated from
/// the viewport to the image's *current* frame, so scrolling never moves the
/// sampling point to a different region because a displaced lens changed size.
private struct DesktopVisionCanvas: View {
    let image: CGImage
    let panels: [CGRect]
    let selectedPanel: Int?
    let bubble: CGRect?
    let magnifying: Bool
    let editing: Bool
    @Binding var focus: CGPoint
    let onClick: (CGPoint) -> Void
    let onManual: (CGRect) -> Void
    @State private var imageFrame = CGRect.zero
    @State private var pointer: CGPoint?
    @State private var draft: CGRect?
    @Namespace private var canvasSpace

    var body: some View {
        GeometryReader { geo in
            let size = DesktopVisionGeometry.displayedSize(
                image: CGSize(width: CGFloat(image.width), height: CGFloat(image.height)),
                viewport: CGSize(width: max(1, geo.size.width - 18), height: max(1, geo.size.height - 18)))
            ScrollView(.vertical) {
                ZStack {
                    Image(decorative: image, scale: 1)
                        .resizable().interpolation(.high)
                        .frame(width: size.width, height: size.height)
                    ForEach(panels.indices, id: \.self) { i in
                        outline(panels[i], size: size, selected: selectedPanel == i, number: i + 1)
                    }
                    if let bubble { outline(bubble, size: size, selected: true, number: nil) }
                    if let draft { outline(draft, size: size, selected: true, number: nil) }
                    if magnifying {
                        Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5)
                            .frame(width: 13, height: 13)
                            .position(x: focus.x * size.width, y: focus.y * size.height)
                            .allowsHitTesting(false)
                    }
                    if editing {
                        Color.clear
                            .contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 8).onChanged { value in
                                draft = ReaderVisionPolicy.manual(from: unit(value.startLocation, size: size),
                                                                  to: unit(value.location, size: size))
                            }.onEnded { value in
                                if let box = ReaderVisionPolicy.manual(from: unit(value.startLocation, size: size),
                                                                        to: unit(value.location, size: size)) { onManual(box) }
                                draft = nil
                            })
                    } else {
                        Color.clear
                            .contentShape(Rectangle())
                            .gesture(SpatialTapGesture().onEnded { onClick(unit($0.location, size: size)) })
                    }
                }
                .frame(width: size.width, height: size.height)
                .background(GeometryReader { frame in
                    Color.clear.preference(key: DesktopVisionFrame.self, value: frame.frame(in: .named(canvasSpace)))
                })
                .frame(maxWidth: .infinity, minHeight: max(size.height, geo.size.height - 18))
                .padding(9)
            }
            .coordinateSpace(name: canvasSpace)
            .onPreferenceChange(DesktopVisionFrame.self) { frame in
                imageFrame = frame
                if magnifying, let pointer, let sample = DesktopVisionGeometry.focus(at: pointer, in: frame) {
                    focus = sample
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    pointer = point
                    if magnifying, let sample = DesktopVisionGeometry.focus(at: point, in: imageFrame) { focus = sample }
                case .ended: pointer = nil
                }
            }
        }
    }

    private func unit(_ point: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: min(1, max(0, point.x / max(1, size.width))),
                y: min(1, max(0, point.y / max(1, size.height))))
    }

    private func outline(_ box: CGRect, size: CGSize, selected: Bool, number: Int?) -> some View {
        let w = box.width * size.width, h = box.height * size.height
        return ZStack(alignment: .topLeading) {
            Rectangle().strokeBorder(selected ? Theme.accent : .white.opacity(0.65), lineWidth: selected ? 3 : 1)
            if let number {
                Text("\(number)").font(.caption.bold().monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(4)
                    .background(selected ? Theme.accent : Color.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 4))
                    .padding(3)
            }
        }
        .frame(width: w, height: h)
        .position(x: box.midX * size.width, y: box.midY * size.height)
        .allowsHitTesting(false)
    }
}

private struct DesktopVisionFrame: PreferenceKey {
    static var defaultValue: CGRect { .zero }
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

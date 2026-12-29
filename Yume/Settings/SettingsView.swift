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

struct SectionTintKey: EnvironmentKey { static let defaultValue = Color(hex: "8E8E93") }
extension EnvironmentValues {
    var sectionTint: Color {
        get { self[SectionTintKey.self] }
        set { self[SectionTintKey.self] = newValue }
    }
}

/// Значок строки в настройках: цвет задаёт раздел, а не случай
struct SettingsIcon: View {
    let name: String
    @Environment(\.sectionTint) private var tint
    var body: some View {
        Image(systemName: name)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: 24, height: 24)
            .accessibilityHidden(true)
    }
}

/// Цвета разделов настроек
enum SettingsTint {
    static let feel = Color(hex: "64D2FF")
    static let reading = Color(hex: "FF9F0A")
    static let playback = Color(hex: "FF375F")
    static let downloads = Color(hex: "0A84FF")
    static let data = Color(hex: "5E5CE6")
    static let profile = Color(hex: "BF5AF2")
    static let backup = Color(hex: "30D158")
    static let dev = Color(hex: "8E8E93")
    static let danger = Color(hex: "FF453A")
}

struct SettingsView: View {
    @State private var selectedSection: DesktopSettingsSection = MacLaunchSmoke.settingsSection ?? .general
    @State private var sectionQuery = ""
    @State private var imageCacheBytes = 0
    @AppStorage("accent.hex") private var accentHex = Theme.defaultAccentHex
    @AppStorage("set.resume") private var resume = true
    @AppStorage("set.autoNext") private var autoNext = true
    @AppStorage("set.kodikDirect") private var kodikDirect = true
    @AppStorage("set.theme") private var appTheme = "system"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("set.platform") private var platform = "anime"
    @AppStorage("set.haptics") private var haptics = true
    @AppStorage("set.keepAwake") private var keepAwake = true
    @AppStorage("manga.mac.sharpen") private var sharpenScans = true
    @AppStorage("set.adult") private var showAdult = true
    @AppStorage("manga.mode.default") private var mangaMode = "auto"
    @AppStorage("manga.spread.rtl") private var mangaSpreadRTL = true
    @AppStorage("manga.spread.cover") private var mangaSpreadCover = false
    @AppStorage("manga.spread.binding") private var mangaBookBinding = false
    @AppStorage("manga.spread.gap") private var mangaGap = 8.0
    @AppStorage("manga.mac.strip.width") private var stripWidth = 760.0
    @AppStorage("manga.mac.counter") private var pageCounter = true
    @AppStorage("manga.mac.fill") private var fillWidth = false
    @AppStorage("manga.auto.speed") private var stripSpeed = 60.0
    @AppStorage("manga.auto.next") private var stripAutoNext = true
    @AppStorage("manga.f.dim") private var mangaDim = 0.0
    @AppStorage("manga.f.warm") private var mangaWarm = 0.0
    @AppStorage("manga.f.gray") private var mangaGray = false
    @AppStorage("anime.player.systemControls") private var systemControls = false
    @AppStorage("anime.player.hideDelay") private var controlsDelay = 3.0
    @AppStorage("reader.font") private var novelFontSize = 18.0
    @AppStorage("reader.lh") private var novelSpacing = 0.4
    @AppStorage("reader.margin") private var novelMargin = 24.0
    @AppStorage("novel.mac.column") private var novelColumn = 720.0
    @AppStorage("reader.theme") private var novelTheme = "dark"
    @AppStorage("reader.bold") private var novelBold = false
    @AppStorage("reader.justify") private var novelJustify = false
    @AppStorage("reader.indent") private var novelIndent = false
    @AppStorage("manga.tapzones") private var tapZones = true
    @AppStorage("manga.anim") private var mangaAnim = "slide"
    @AppStorage("manga.autobg") private var mangaAutoBG = false
    @AppStorage("novel.mode") private var novelMode = "pages"
    @AppStorage("novel.anim") private var novelAnim = "book"
    @AppStorage("off.wifi") private var offWifi = false
    @AppStorage("off.prefetch") private var offPrefetch = false
    @AppStorage("off.limitGB") private var offLimit = 0
    @AppStorage("off.overflow") private var offOverflow = "refuse"
    @ObservedObject private var mangaOffline = OfflineStore.manga
    @ObservedObject private var novelOffline = OfflineStore.shared
    private var offline: OfflineStore { LibSite.current.isManga ? mangaOffline : novelOffline }
    @State private var confirmRestore = false
    @State private var confirmOffline = false
    @ObservedObject private var auth = AuthStore.shared
    @State private var info: String?
    @State private var shareItem: ShareItem?
    @State private var restored = false
    @State private var showRestartAlert = false
    @State private var backupInfo = ""
    @State private var backupBusy = false
    @State private var backupFileDate: Date?
    @State private var confirmSignOut = false
    @State private var confirmHistory = false
    @State private var confirmFavorites = false
    @AppStorage("backup.sent") private var backupSent: Double = 0

    @MainActor private func finishRestore() async {
        guard !backupBusy else { return }
        backupBusy = true
        backupInfo = "Восстанавливаем данные…"
        defer { backupBusy = false }
        let result = await BackupManager.restoreAppFolderCopy()
        if let n = result.count {
            backupInfo = "Восстановлено записей: \(n). \(result.message)"
            restored = true
            showRestartAlert = true
            Haptics.success()
        } else {
            backupInfo = result.message + " Текущие данные не заменены."
        }
        backupFileDate = await BackupManager.lastAutoDate()
    }

    @MainActor private func prepareBackupShare() async {
        guard !backupBusy else { return }
        backupBusy = true
        backupInfo = "Подготавливаем копию…"
        defer { backupBusy = false }
        if let u = await BackupManager.prepareShare() {
            backupSent = Date().timeIntervalSince1970
            backupFileDate = await BackupManager.lastAutoDate()
            backupInfo = ""
            shareItem = ShareItem(url: u)
        } else {
            backupInfo = "Не удалось подготовить файл."
        }
    }

    private let presets: [(String, String)] = [
        ("Фиолетовый", "A87AFF"), ("Розовый", "FF6FA8"), ("Синий", "4F9DFF"),
        ("Бирюзовый", "2EC4B6"), ("Зелёный", "5BD16A"), ("Оранжевый", "FF9F43"), ("Красный", "FF5A5F")
    ]
    private let platforms: [(String, String, String, Bool)] = MacPlatform.allCases.map {
        ($0.rawValue, $0.title, $0.siteName, true)
    }

    private var platformHint: String {
        switch platform {
        case "ranobe": return "Ранобэ: читалка с темами и шрифтами, скачивание глав для чтения без сети."
        case "manga": return "Манга: страницы или лента, комментарии к главам, прогресс чтения."
        case "hentai": return "HentaiLib (18+): та же читалка, что у манги; избранное и история отдельные."
        default: return "Аниме: плеер с озвучкой и субтитрами, комментарии к сериям, автопереход."
        }
    }

    private func choosePlatform(_ id: String) {
        guard platform != id else { return }
        Haptics.bump()
        let name = platforms.first { $0.0 == id }?.1 ?? ""
        AppRouter.shared.toast = "Платформа: \(name)"
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { platform = id }
    }

    private func iconBadge(_ name: String) -> some View { SettingsIcon(name: name) }

    private var rowDivider: some View { Divider().padding(.leading, 36) }

    private func listCard<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 0) { content() }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.09), lineWidth: 1))
    }

    private func section<C: View>(_ title: String, tint: Color = SettingsTint.dev, footer: String? = nil,
                                  @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader).padding(.horizontal, 3)
            listCard { content() }
                .environment(\.sectionTint, tint)
            if let footer {
                Text(footer.noHyphens).font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal, 3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Короткое название в одну строку и, если нужно, серая подпись под ним
    private func rowText(_ title: String, _ subtitle: String?, tint: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.body).foregroundStyle(tint).fixedSize(horizontal: false, vertical: true)
            if let subtitle {
                Text(subtitle.noHyphens).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func toggleRow(_ icon: String, _ title: String, _ subtitle: String? = nil, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) {
            HStack(spacing: 10) {
                iconBadge(icon)
                rowText(title, subtitle)
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .tint(Theme.accent)
        .padding(.vertical, 10)
    }

    private func sliderRow(_ title: String, _ binding: Binding<Double>, in range: ClosedRange<Double>,
                           step: Double, value: (Double) -> String) -> some View {
        let bounded = Binding<Double>(get: {
            let v = binding.wrappedValue
            return v.isFinite ? min(max(v, range.lowerBound), range.upperBound) : range.lowerBound
        }, set: { binding.wrappedValue = $0 })
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer(minLength: 4)
                Text(value(bounded.wrappedValue)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: bounded, in: range, step: step)
                .tint(Theme.accent).accessibilityLabel(title)
        }
        .padding(.vertical, 10)
    }

    private func actionRow(_ icon: String, _ title: String, _ subtitle: String? = nil, tint: Color = .primary,
                           _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 12) {
                iconBadge(icon)
                rowText(title, subtitle, tint: tint)
                Spacer(minLength: 0)
            }
            .padding(.vertical, subtitle == nil ? 12 : 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }

    private func linkRow<D: View>(_ icon: String, _ title: String, _ subtitle: String? = nil, value: String? = nil,
                                  @ViewBuilder _ dest: @escaping () -> D) -> some View {
        NavigationLink {
            dest()
        } label: {
            HStack(spacing: 12) {
                iconBadge(icon)
                rowText(title, subtitle)
                Spacer(minLength: 8)
                if let value { Text(value).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, subtitle == nil ? 12 : 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }

    private func textRow(_ t: String) -> some View {
        Text(t.noHyphens).font(.subheadline).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 12)
    }

    private func segRow(_ title: String, _ sel: Binding<String>, _ options: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Picker(title, selection: sel) {
                ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
            }
            .pickerStyle(.segmented)
        }
        .padding(.vertical, 12)
    }

    // MARK: внешний вид

    private var platformSwitch: some View {
        section("Платформа", footer: platformHint) {
            Picker("Активная платформа", selection: Binding(get: { platform }, set: choosePlatform)) {
                ForEach(MacPlatform.allCases) { item in
                    Label(item.title, systemImage: item.icon).tag(item.rawValue)
                }
            }
            .pickerStyle(.menu)
            .padding(.vertical, 10)
        }
    }

    private var appearanceBlock: some View {
        section("Цвет и тема", tint: SettingsTint.feel) {
            segRow("Оформление", $appTheme, [("system", "Системное"), ("dark", "Тёмное"), ("light", "Светлое")])
            rowDivider
            VStack(alignment: .leading, spacing: 10) {
                Text("Акцентный цвет").font(.subheadline)
                HStack(spacing: 5) {
                    ForEach(presets, id: \.1) { preset in
                        let on = AccentContrast.normalized(accentHex) == preset.1
                        Button { accentHex = preset.1 } label: {
                            Circle().fill(Color(hex: preset.1))
                                .frame(width: 26, height: 26)
                                .overlay {
                                    if on {
                                        Image(systemName: "checkmark").font(.caption.bold())
                                            .foregroundStyle(AccentContrast.usesDarkText(preset.1) ? Color.black : Color.white)
                                    }
                                }
                                .padding(3)
                                .overlay(Circle().strokeBorder(on ? Color.primary.opacity(0.55) : Color.clear, lineWidth: 1.5))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(preset.0)
                        .accessibilityAddTraits(on ? .isSelected : [])
                        .help(preset.0)
                    }
                    Spacer(minLength: 0)
                    ColorPicker("Свой цвет", selection: Binding(get: { Color(hex: AccentContrast.normalized(accentHex)) },
                              set: { accentHex = $0.hexString }), supportsOpacity: false)
                        .labelsHidden()
                        .accessibilityLabel("Свой акцентный цвет")
                }
            }
            .padding(.vertical, 12)
        }
    }

    // MARK: чтение и просмотр

    private var feelBlock: some View {
        section("Поведение", tint: SettingsTint.feel) {
            toggleRow("sun.max", "Не гасить экран", "Во время чтения или просмотра", $keepAwake)
            rowDivider
            toggleRow("hand.tap", "Тактильный отклик", "На поддерживаемых устройствах ввода", $haptics)
            rowDivider
            toggleRow("exclamationmark.shield", "Показывать 18+", "В каталоге и поиске; нужен вход в аккаунт", $showAdult)
        }
    }

    private var ranobeBlock: some View {
        VStack(alignment: .leading, spacing: 18) {
            section("Режим чтения", tint: SettingsTint.reading) {
                segRow("Режим", $novelMode, [("pages", "Страницы"), ("scroll", "Прокрутка")])
                rowDivider
                segRow("Листание", $novelAnim, [("slide", "Сдвиг"), ("fade", "Плавно"), ("book", "Как в книге")])
            }
            section("Текст", tint: SettingsTint.reading, footer: "Шрифт и дополнительные темы также доступны в самой читалке.") {
                sliderRow("Размер текста", $novelFontSize, in: 12...34, step: 1) { "\(Int($0)) пт" }
                rowDivider
                sliderRow("Межстрочный интервал", $novelSpacing, in: 0.15...0.9, step: 0.05) { "\(Int(($0 * 100).rounded()))%" }
                rowDivider
                sliderRow("Ширина колонки", $novelColumn, in: 480...1050, step: 10) { "\(Int($0)) пт" }
                rowDivider
                sliderRow("Поля", $novelMargin, in: 8...48, step: 2) { "\(Int($0)) пт" }
                rowDivider
                toggleRow("bold", "Жирный шрифт", nil, $novelBold)
                rowDivider
                toggleRow("text.justify", "Выравнивание по ширине", "При горизонтальном чтении", $novelJustify)
                rowDivider
                toggleRow("text.indent", "Красная строка", "При горизонтальном чтении", $novelIndent)
                rowDivider
                Picker("Тема чтения", selection: $novelTheme) {
                    ForEach([("auto", "Системная"), ("light", "Светлая"), ("dark", "Тёмная"), ("black", "Чёрная"),
                             ("ambient", "Как вокруг"), ("quiet", "Тишина"), ("paper", "Бумага"),
                             ("accent", "Акцент"), ("sepia", "Покой"), ("focus", "Фокус")], id: \.0) { item in
                        Text(item.1).tag(item.0)
                    }
                }
                .pickerStyle(.menu).padding(.vertical, 10)
            }
        }
    }

    private var mangaBlock: some View {
        VStack(alignment: .leading, spacing: 18) {
            section("Режим чтения", tint: SettingsTint.reading, footer: "Общие значения применяются к тайтлам без собственных настроек.") {
                segRow("Режим по умолчанию", $mangaMode, [("auto", "Авто"), ("pages", "Одна"), ("spread", "Две"), ("scroll", "Лента")])
                rowDivider
                toggleRow("doc.text", "Счётчик страниц", "В полноэкранном режиме", $pageCounter)
                rowDivider
                toggleRow("hand.point.up.left", "Щелчок по краям", "Листает отдельные страницы", $tapZones)
            }
            section("Манга · страницы и развороты", tint: SettingsTint.reading) {
                toggleRow("book.pages", "Справа налево", "Первая страница справа, вторая слева", $mangaSpreadRTL)
                rowDivider
                toggleRow("book.pages", "Книжный переплёт", "Мягкая тень только в зазоре разворота", $mangaBookBinding)
                rowDivider
                sliderRow("Зазор между страницами", $mangaGap, in: 0...24, step: 1) { "\(Int($0)) пт" }
                rowDivider
                toggleRow("doc", "Первая страница отдельно", "Для двухстраничного режима", $mangaSpreadCover)
                rowDivider
                toggleRow("arrow.left.and.right", "По ширине окна", "В одностраничном режиме", $fillWidth)
                rowDivider
                segRow("Листание", $mangaAnim, [("slide", "Сдвиг"), ("fade", "Плавно"), ("book", "Как в книге")])
                rowDivider
                toggleRow("sparkles", "Чёткость маленьких сканов", "Увеличение с резкостью для обычных страниц", $sharpenScans)
            }
            section("Манхва · вертикальная лента", tint: SettingsTint.reading,
                    footer: "Высокое качество ленты включено автоматически. ↑ / ↓ и пробел прокручивают почти на высоту окна.") {
                sliderRow("Ширина ленты", $stripWidth, in: 360...1800, step: 20) { "\(Int($0)) пт" }
                rowDivider
                sliderRow("Скорость автопрокрутки", $stripSpeed, in: 15...240, step: 5) { "\(Int($0)) пт/с" }
                rowDivider
                toggleRow("forward.end", "Автопереход на главу", "При автопрокрутке", $stripAutoNext)
            }
            section("Изображение и комфорт", tint: SettingsTint.reading) {
                toggleRow("rectangle.inset.filled", "Фон под страницу", "Подбор белого или чёрного фона", $mangaAutoBG)
                rowDivider
                sliderRow("Затемнение", $mangaDim, in: 0...0.7, step: 0.05) { "\(Int(($0 * 100).rounded()))%" }
                rowDivider
                sliderRow("Тёплый фильтр", $mangaWarm, in: 0...0.5, step: 0.025) { "\(Int(($0 * 200).rounded()))%" }
                rowDivider
                toggleRow("circle.lefthalf.filled", "Чёрно-белый режим", nil, $mangaGray)
            }
        }
    }

    private var playbackBlock: some View {
        VStack(alignment: .leading, spacing: 18) {
            section("Воспроизведение", tint: SettingsTint.playback) {
                toggleRow("bolt.fill", "Прямой поток Kodik", "При доступном прямом потоке вместо веб-плеера", $kodikDirect)
                rowDivider
                toggleRow("gobackward", "С места остановки", "Продолжать с сохранённой позиции", $resume)
                rowDivider
                toggleRow("forward.end.fill", "Автопереход", "Следующая серия после окончания", $autoNext)
            }
            section("Управление и полный экран", tint: SettingsTint.playback,
                    footer: "F или двойной щелчок по прямому видеопотоку — полноэкранный режим. Esc — выход, H — показать управление. Веб-провайдеры управляют своими элементами самостоятельно.") {
                toggleRow("pip", "Системные элементы AVKit", "Для прямого видео; доступность PiP и AirPlay зависит от потока", $systemControls)
                rowDivider
                Picker("Скрытие управления", selection: $controlsDelay) {
                    Text("Не скрывать").tag(0.0)
                    ForEach([2.0, 3.0, 5.0, 8.0, 10.0], id: \.self) { delay in
                        Text("\(Int(delay)) сек.").tag(delay)
                    }
                }
                .pickerStyle(.menu).padding(.vertical, 10)
            }
        }
    }

    // MARK: данные

    private var downloadsBlock: some View {
        section("Загрузки", tint: SettingsTint.downloads) {
            if MacNavigationPolicy.platform(platform).supportsDownloads {
                linkRow("arrow.down.circle.fill", "Скачанное", "Текущее хранилище",
                        value: offline.allEntries.isEmpty ? "пусто" : "\(offline.allEntries.count) · \(fmtBytes(offline.totalBytes))") { OfflineLibraryView() }
                rowDivider
            } else {
                textRow("Для управления скачанными главами переключите платформу на мангу или ранобэ. Лимит ниже общий для всех загрузок.")
                rowDivider
            }
            HStack(spacing: 12) {
                iconBadge("externaldrive.fill")
                rowText("Лимит места", nil)
                Spacer(minLength: 8)
                Picker("Лимит места", selection: $offLimit) {
                    Text("Без лимита").tag(0)
                    ForEach([1, 2, 3, 5, 10, 20, 50], id: \.self) { Text("\($0) ГБ").tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(.secondary)
            }
            .padding(.vertical, 6)
            if offLimit > 0 {
                rowDivider
                segRow("При превышении", $offOverflow, [("refuse", "Отказаться"), ("purge", "Удалять прочитанное")])
                textRow("Занято \(fmtBytes(OfflineStore.usedBytes)) из \(offLimit) ГБ. «Отказаться» — загрузка встанет на лимите, «Удалять прочитанное» — сначала сотрутся самые давние прочитанные главы.")
            }
            rowDivider
            toggleRow("wifi", "Только по Wi‑Fi", nil, $offWifi)
            rowDivider
            toggleRow("arrow.down.to.line", "Докачивать вперёд", "Предзагрузка следующих глав, где поддерживается", $offPrefetch)
            if MacNavigationPolicy.platform(platform).supportsDownloads && offline.totalBytes > 0 {
                rowDivider
                actionRow("trash.fill", "Удалить все загрузки", LibSite.current.isManga ? "Манга и HentaiLib используют общее хранилище" : "Хранилище ранобэ", tint: .red) { confirmOffline = true }
            }
        }
        .confirmationDialog("Удалить все скачанные главы из текущего хранилища?", isPresented: $confirmOffline, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) { offline.removeAll() }
        }
    }

    private var dataBlock: some View {
        section("Данные", tint: SettingsTint.data, footer: info) {
            HStack(spacing: 12) {
                iconBadge("photo.stack.fill")
                rowText("Кэш картинок", "обложки и просмотренные страницы")
                Spacer(minLength: 8)
                Text(fmtBytes(imageCacheBytes)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                Button("Очистить") {
                    Haptics.tap()
                    ImageLoader.clearAllCaches()
                    imageCacheBytes = ImageLoader.cachesBytes
                    info = "Кэш картинок очищен. Скачанные главы на месте."
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .buttonStyle(.pressable)
                .disabled(imageCacheBytes == 0)
            }
            .padding(.vertical, 9)
            .onAppear { imageCacheBytes = ImageLoader.cachesBytes }
        }
    }

    /// Шапка, аватарка и статистика — одним разделом
    private var profileLookBlock: some View {
        section("Профиль", tint: SettingsTint.profile) {
            linkRow("paintbrush.fill", "Шапка и аватарка", "фото, GIF или видео — видны только тебе") { ProfileAppearanceView() }
            rowDivider
            linkRow("chart.bar.xaxis", "Моя активность", "серия дней, сколько прочитано и просмотрено") { StatsView() }
        }
    }

    /// Сбросы отдельно от обычных пунктов, каждый — с подтверждением
    private var resetBlock: some View {
        section("Сброс", tint: SettingsTint.danger,
                footer: auth.user != nil ? "Тайтлы из твоих списков на сайте вернутся в «Избранное» при следующей синхронизации." : nil) {
            actionRow("clock.arrow.circlepath", "Сбросить историю", "прогресс чтения и просмотра", tint: .red) { confirmHistory = true }
            rowDivider
            actionRow("heart.slash.fill", "Очистить избранное", "на всех платформах", tint: .red) { confirmFavorites = true }
        }
        .confirmationDialog("Сбросить историю просмотра и чтения?", isPresented: $confirmHistory, titleVisibility: .visible) {
            Button("Сбросить", role: .destructive) {
                ProgressStore.shared.clear(); HistoryStore.shared.clear()
                HistoryStore.novels.clear(); HistoryStore.manga.clear(); HistoryStore.hentai.clear(); ReadStore.shared.clear(); ReadPosStore.shared.clear()
                info = "История просмотра и чтения сброшена"
            }
        }
        .confirmationDialog("Очистить избранное?", isPresented: $confirmFavorites, titleVisibility: .visible) {
            Button("Очистить", role: .destructive) {
                FavoritesStore.shared.clear(); FavoritesStore.novels.clear(); FavoritesStore.manga.clear(); FavoritesStore.hentai.clear()
                info = "Избранное очищено. Личные коллекции, оценки и теги сохранены."
            }
        }
    }

    private var hasDataToLose: Bool {
        !(FavoritesStore.shared.items.isEmpty && FavoritesStore.novels.items.isEmpty
          && FavoritesStore.manga.items.isEmpty && FavoritesStore.hentai.items.isEmpty
          && HistoryStore.shared.items.isEmpty && HistoryStore.novels.items.isEmpty
          && HistoryStore.manga.items.isEmpty && HistoryStore.hentai.items.isEmpty)
    }

    @ViewBuilder
    private var backupWarning: some View {
        let days = backupSent == 0 ? nil : Int((Date().timeIntervalSince1970 - backupSent) / 86400)
        if hasDataToLose, days == nil || days! >= 7 {
            Button {
                Task { await prepareBackupShare() }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.icloud.fill").font(.title3).foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(days.map { "Копия не отправлялась \($0) дн." } ?? "Копия ещё не отправлялась")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        Text("Скопируй файл в iCloud Drive или на другой диск: при переустановке данные не пропадут.".noHyphens)
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "square.and.arrow.up").foregroundStyle(Theme.accent)
                }
                .padding(14)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.orange.opacity(0.35), lineWidth: 0.5))
            }
            .buttonStyle(.pressable)
        }
    }

    /// Внутри только действия, пояснение — подписью под карточкой
    private var backupBlock: some View {
        section("Резервная копия", tint: SettingsTint.backup,
                footer: "Прогресс, избранное, история и настройки. Файл обновляется автоматически. Для переноса положи копию в Документы и подтверди восстановление. Перед импортом текущие настройки сохраняются отдельно.") {
            HStack(spacing: 12) {
                iconBadge("folder.fill")
                rowText("Файл копии",
                        "Документы · Yume-backup.plist" + (backupFileDate.map { " · \(ruDate($0))" } ?? ""))
                Spacer(minLength: 0)
            }
            .padding(.vertical, 9)
            rowDivider
            actionRow("arrow.down.doc.fill", "Загрузить копию", "из папки Документы") {
                confirmRestore = true
            }
            rowDivider
            actionRow("square.and.arrow.up.fill", "Отправить копию", "в Finder, AirDrop, почту и т. п.") {
                Task { await prepareBackupShare() }
            }
            if restored {
                rowDivider
                actionRow("power", "Закрыть приложение", "чтобы применить копию") { NSApp.terminate(nil) }
            }
            if backupBusy {
                ProgressView().controlSize(.small)
            }
            if !backupInfo.isEmpty {
                rowDivider
                textRow(backupInfo)
            }
        }
        .disabled(backupBusy)
        .task { backupFileDate = await BackupManager.lastAutoDate() }
        .confirmationDialog("Восстановить данные из копии?", isPresented: $confirmRestore, titleVisibility: .visible) {
            Button("Восстановить", role: .destructive) {
                Task { await finishRestore() }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Значения из файла заменят соответствующие текущие записи. Перед импортом создаётся контрольная копия.")
        }
        .macSheet(item: $shareItem, size: .compact, showsClose: false) { item in ShareSheet(url: item.url) }
    }

    private var devBlock: some View {
        section("Сеть и диагностика", tint: SettingsTint.dev) {
            linkRow("network", "Сеть и запросы", "Очередь, ограничения и кэш каталога") { NetworkStatusView() }
            rowDivider
            linkRow("waveform.path.ecg", "Журнал запросов сайта", "чтобы настроить синхронизацию с сайтом") { SiteLogView() }
            rowDivider
            linkRow("globe", "Любой сайт", "открыть адрес и записать все его запросы") { AnySiteLogView() }
        }
    }

    private var accountBlock: some View {
        section("Учётная запись", tint: SettingsTint.profile) {
            if let u = auth.user {
                HStack(spacing: 10) {
                    iconBadge("person.crop.circle")
                    rowText(u.username, "Аккаунт Lib")
                    Spacer()
                    Button("Выйти", role: .destructive) { confirmSignOut = true }
                        .buttonStyle(.bordered)
                }
                .padding(.vertical, 10)
            } else {
                textRow("Для входа откройте раздел «Профиль».")
            }
        }
    }

    private var versionFooter: some View {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let host = URL(string: LibSite.current.origin)?.host ?? "animelib.org"
        return VStack(spacing: 2) {
            Text("Yume \(v)").font(.footnote.weight(.semibold))
            Text("Данные: \(host) · неофициальное приложение")
                .font(.caption)
        }
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }

    private var matchingSections: [DesktopSettingsSection] { DesktopSettingsSection.matching(sectionQuery) }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Найти раздел", text: $sectionQuery)
                .textFieldStyle(.plain)
                .accessibilityLabel("Поиск разделов настроек")
            if !sectionQuery.isEmpty {
                Button { sectionQuery = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Очистить поиск")
            }
        }
        .padding(9)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    private var settingsSidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Настройки").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            searchField
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(matchingSections) { category in
                        Button { selectedSection = category } label: {
                            HStack(spacing: 9) {
                                Image(systemName: category.symbol).frame(width: 21)
                                Text(category.title).multilineTextAlignment(.leading)
                                Spacer(minLength: 1)
                            }
                            .font(.subheadline.weight(selectedSection == category ? .semibold : .regular))
                            .foregroundStyle(selectedSection == category ? Theme.accent : Color.primary)
                            .padding(.horizontal, 10).padding(.vertical, 9)
                            .background(selectedSection == category ? Theme.accent.opacity(0.13) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selectedSection == category ? .isSelected : [])
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(width: 212)
        .background(Color.primary.opacity(0.035))
    }

    private var compactNavigation: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Настройки").font(.title2.weight(.semibold))
            searchField
            if !matchingSections.isEmpty {
                Picker("Раздел", selection: $selectedSection) {
                    ForEach(matchingSections) { category in
                        Label(category.title, systemImage: category.symbol).tag(category)
                    }
                }
                .pickerStyle(.menu)
            }
        }
        .padding(14)
    }

    @ViewBuilder private var sectionContent: some View {
        switch selectedSection {
        case .general: platformSwitch; feelBlock
        case .appearance: appearanceBlock
        case .manga: mangaBlock
        case .novel: ranobeBlock
        case .playback: playbackBlock
        case .downloads: downloadsBlock
        case .account: accountBlock; profileLookBlock
        case .backup: backupWarning; backupBlock; EcosystemSettingsPanel(); ContinuitySettingsView(); dataBlock; resetBlock
        case .advanced: devBlock; versionFooter
        }
    }

    private var settingsDetail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if matchingSections.isEmpty {
                    ContentUnavailableView.search(text: sectionQuery)
                        .frame(maxWidth: .infinity, minHeight: 220)
                } else {
                    Text(selectedSection.title)
                        .font(.title.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    sectionContent
                }
            }
            .padding(22)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .id(selectedSection)
        .onAppear { MacLaunchSmoke.markSettings(selectedSection) }
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                if DesktopSettingsSection.usesSidebar(width: Double(geo.size.width)) {
                    HStack(spacing: 0) {
                        settingsSidebar
                        Divider()
                        settingsDetail
                    }
                } else {
                    VStack(spacing: 0) {
                        compactNavigation
                        Divider()
                        settingsDetail
                    }
                }
            }
            .background(AppBackground())
            .onChange(of: sectionQuery) { _, _ in
                if !matchingSections.contains(selectedSection), let first = matchingSections.first {
                    selectedSection = first
                }
            }
            .confirmationDialog("Выйти из аккаунта?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Выйти", role: .destructive) { auth.signOut() }
                Button("Отмена", role: .cancel) {}
            }
            .alert("Данные восстановлены", isPresented: $showRestartAlert) {
                Button("Закрыть приложение") { UserDefaults.standard.synchronize(); NSApp.terminate(nil) }
            } message: {
                Text("Чтобы применить копию, откройте Yume снова после закрытия.")
            }
        }
    }
}

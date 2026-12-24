import SwiftUI
import Charts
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

// MARK: - Статистика
struct DayActivity: Codable {
    var watch: Double = 0
    var episodes = 0
    var novels = 0
    var manga = 0
    /// Время чтения (манга, хентай, ранобэ) в секундах — старые данные, больше не пополняется
    var read: Double = 0
    /// Сколько раз за день открывалась серия (даже недосмотренная) — для «дней подряд»
    var opened = 0

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        watch = (try? c.decode(Double.self, forKey: .watch)) ?? 0
        episodes = (try? c.decode(Int.self, forKey: .episodes)) ?? 0
        novels = (try? c.decode(Int.self, forKey: .novels)) ?? 0
        manga = (try? c.decode(Int.self, forKey: .manga)) ?? 0
        read = (try? c.decode(Double.self, forKey: .read)) ?? 0
        opened = (try? c.decode(Int.self, forKey: .opened)) ?? 0
    }
}

@MainActor
final class ActivityStore: ObservableObject {
    static let shared = ActivityStore()
    @Published private(set) var days: [String: DayActivity] = [:]
    private let key = "activity.v1"
    private var dirty = false
    private var lastSave = Date.distantPast

    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static func dayKey(_ d: Date = Date()) -> String { fmt.string(from: d) }

    init() {
        if let d = UserDefaults.standard.data(forKey: key),
           let v = try? JSONDecoder().decode([String: DayActivity].self, from: d) { days = v }
    }

    private func mutate(_ f: (inout DayActivity) -> Void) {
        let k = Self.dayKey()
        var d = days[k] ?? DayActivity()
        f(&d)
        days[k] = d
        dirty = true
        if Date().timeIntervalSince(lastSave) > 30 { flush() }
    }

    func addEpisode() { mutate { $0.episodes += 1 } }
    func episodeOpened() { mutate { $0.opened += 1 } }
    func addChapter(manga: Bool) {
        mutate { if manga { $0.manga += 1 } else { $0.novels += 1 } }
    }

    func flush() {
        guard dirty, !BackupManager.didRestore else { return }
        if let d = try? JSONEncoder().encode(days) {
            UserDefaults.standard.set(d, forKey: key)
            dirty = false
            lastSave = Date()
        }
    }
}

struct StatsView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject private var act = ActivityStore.shared
    @ObservedObject private var prog = ProgressStore.shared
    @ObservedObject private var reads = ReadStore.shared
    @State private var chart = 0
    @State private var period = 7
    @State private var selectedDay: String?

    private struct Bar: Identifiable {
        let id: String
        let label: String
        let value: Double
    }

    private func lastDays(_ n: Int) -> [(String, Date)] {
        let cal = Calendar.current
        var out: [(String, Date)] = []
        for i in (0..<n).reversed() {
            if let d = cal.date(byAdding: .day, value: -i, to: Date()) { out.append((ActivityStore.dayKey(d), d)) }
        }
        return out
    }

    private func total(_ n: Int, _ f: (DayActivity) -> Double) -> Double {
        var t = 0.0
        for (k, _) in lastDays(n) { t += f(act.days[k] ?? DayActivity()) }
        return t
    }

    private var streak: Int {
        let cal = Calendar.current
        func active(_ d: Date) -> Bool {
            guard let a = act.days[ActivityStore.dayKey(d)] else { return false }
            // день считается, если читал, досмотрел серию или хотя бы открывал её
            // (watch и read — минуты из старых версий, чтобы прошлые дни тоже засчитывались)
            return a.episodes > 0 || a.novels > 0 || a.manga > 0 || a.opened > 0 || a.watch > 0 || a.read > 0
        }
        var day = Date()
        if !active(day) { day = cal.date(byAdding: .day, value: -1, to: day) ?? day }
        var n = 0
        while active(day), n < 3650 {
            n += 1
            guard let prev = cal.date(byAdding: .day, value: -1, to: day) else { break }
            day = prev
        }
        return n
    }

    private var episodesFinished: Int { prog.items.values.filter { $0.finished }.count }
    private func chapters(site: String) -> Int {
        reads.read.reduce(0) { total, pair in
            guard let key = Int(pair.key), UniversalSearchPolicy.noteIdentity(key)?.site == site else { return total }
            return total + pair.value.count
        }
    }

    private func chaptersIn(_ n: Int) -> Int {
        Int(total(n) { Double($0.novels + $0.manga) })
    }

    private var bars: [Bar] {
        let f = DateFormatter()
        f.dateFormat = "dd.MM"
        var out: [Bar] = []
        for (k, d) in lastDays(period) {
            let a = act.days[k] ?? DayActivity()
            let v = chart == 0 ? Double(a.novels + a.manga) : Double(a.episodes)
            out.append(Bar(id: k, label: f.string(from: d), value: v))
        }
        return out
    }

    private func tile(_ title: String, _ value: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: icon).foregroundStyle(Theme.accent)
            Text(value).font(.title2.bold())
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }

    var body: some View {
        let list = bars
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Моя активность").font(.largeTitle.bold())
                Text("Локальная статистика на всех платформах").foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 280 : 180), spacing: 12)], spacing: 12) {
                    tile("Дней подряд", "\(streak)", "flame.fill")
                    tile("Серий досмотрено", "\(episodesFinished)", "checkmark.circle.fill")
                    tile("Глав за неделю", "\(chaptersIn(7))", "book.fill")
                    tile("Глав за месяц", "\(chaptersIn(30))", "books.vertical.fill")
                    tile("Глав манги прочитано", "\(chapters(site: "manga"))", "photo.on.rectangle")
                    tile("Глав ранобэ прочитано", "\(chapters(site: "ranobe"))", "text.book.closed.fill")
                    tile("Глав HentaiLib прочитано", "\(chapters(site: "hentai"))", "book.closed")
                }

                VStack(alignment: .leading, spacing: 10) {
                    Picker("Тип активности", selection: $chart) {
                        Text("Чтение, глав").tag(0)
                        Text("Просмотр, серий").tag(1)
                    }
                    .pickerStyle(.segmented)
                    Picker("Период", selection: $period) {
                        Text("7 дней").tag(7)
                        Text("30 дней").tag(30)
                        Text("90 дней").tag(90)
                    }
                    .pickerStyle(.segmented)
                    Text("\(Int(list.reduce(0) { $0 + $1.value })) " + (chart == 0 ? "глав" : "серий") + " за период")
                        .font(.headline.monospacedDigit())
                    Chart(list) { b in
                        BarMark(x: .value("Дата", b.label), y: .value("Количество", b.value))
                            .foregroundStyle(selectedDay == nil || selectedDay == b.id ? Theme.accent : Theme.accent.opacity(0.30))
                            .accessibilityLabel(b.label)
                            .accessibilityValue("\(Int(b.value))")
                    }
                    .chartXAxis {
                        AxisMarks(values: list.enumerated().compactMap { index, bar in
                            index % max(1, period / 6) == 0 ? bar.label : nil
                        })
                    }
                    .chartYScale(domain: 0...max(1, list.map { $0.value }.max() ?? 1))
                    .frame(height: 260)
                    Picker("День", selection: $selectedDay) {
                        Text("Выбрать день").tag(nil as String?)
                        ForEach(list) { b in
                            Text("\(b.label): \(Int(b.value))").tag(Optional(b.id))
                        }
                    }
                    .onChange(of: period) { _, _ in selectedDay = nil }
                    if let day = list.first(where: { $0.id == selectedDay }) {
                        Text("\(day.label) · \(Int(day.value)) " + (chart == 0 ? "глав" : "серий"))
                            .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    }

                }
                .padding(14)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))

                Text("Считаются прочитанные главы, досмотренные серии и дни подряд. Дни с открытием серии также входят в серию активности. График глав объединяет мангу, HentaiLib и ранобэ. Время не отслеживается.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(22)
            .frame(maxWidth: 1200, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(AppBackground())
        .navigationTitle("Статистика")
        .navigationBarTitleDisplayMode(.inline)
    }
}


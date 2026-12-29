import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct ConnectSettingsPanel: View {
    @ObservedObject private var publisher = ConnectPublisher.shared
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var consent = false
    @State private var picker = false
    @State private var error: String?
    @State private var disconnect = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SwiftUI.Label("Yume Connect", systemImage: "link").font(.headline).accessibilityAddTraits(.isHeader)
            if publisher.hasFolder {
                Text(publisher.permitted ? "Обмен сводкой включён" : "Обмен приостановлен или выключен")
                    .font(.subheadline.weight(.medium))
                if let last = publisher.lastPublished {
                    Text("Последнее обновление: " + last.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                }
                if publisher.busy { ProgressView("Обновление…") }
                if publisher.enabled {
                    Button("Обновить сейчас") {
                        Task { await publisher.publishIfDue(allowData: EcosystemSync.shared.canPublishConnect, force: true) }
                    }.buttonStyle(.borderedProminent).disabled(publisher.busy)
                }
                Button(publisher.enabled ? "Отключить и удалить мой файл" : "Повторить удаление файла", role: .destructive) {
                    disconnect = true
                }.buttonStyle(.bordered).disabled(publisher.busy)
            } else {
                Text("Передаёт Нино ограниченную сводку: до 120 избранных тайтлов, число новых частей и до 12 недавних позиций. Только аниме, манга и ранобэ. Не передаёт заметки, ссылки, файлы и токены.")
                    .font(.subheadline)
                Toggle("Разрешаю публиковать сводку моего аккаунта в отдельную личную папку", isOn: $consent)
                Button { picker = true } label: { SwiftUI.Label("Выбрать папку Connect", systemImage: "folder.badge.plus") }
                    .buttonStyle(.borderedProminent).disabled(!consent)
            }
            if !publisher.message.isEmpty { Text(publisher.message).font(.caption) }
            if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
            Text("Выберите отдельную приватную папку iCloud Drive или локальную папку; не папку полного бэкапа. Сводка обновляется примерно раз в минуту при активном Yume. Сведения не шифруются самим приложением, не являются push-уведомлениями и могут остаться у получателя после отключения. Нино показывает возраст данных; через 24 часа они скрываются. Telegram требует отдельного подключения моста.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if reduceTransparency || contrast == .increased {
                #if os(iOS)
                RoundedRectangle(cornerRadius: 20).fill(Color(uiColor: .secondarySystemGroupedBackground))
                #else
                RoundedRectangle(cornerRadius: 20).fill(Color(nsColor: .windowBackgroundColor))
                #endif
            } else {
                RoundedRectangle(cornerRadius: 20).fill(.regularMaterial)
            }
        }
        .fileImporter(isPresented: $picker, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            do {
                guard consent, let folder = try result.get().first else { return }
                try publisher.connect(folder)
                consent = false; error = nil
                Task { await publisher.publishIfDue(allowData: EcosystemSync.shared.canPublishConnect, force: true) }
            } catch let failure { error = failure.localizedDescription }
        }
        .confirmationDialog("Отключить Yume Connect?", isPresented: $disconnect, titleVisibility: .visible) {
            Button("Выключить и удалить", role: .destructive) { Task { await publisher.disconnect() } }
            Button("Отмена", role: .cancel) {}
        } message: { Text("Удаляется только сводка этого устройства. Локальная библиотека, синхронизация и файлы других устройств останутся.") }
    }
}

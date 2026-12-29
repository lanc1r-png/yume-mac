import SwiftUI
import UniformTypeIdentifiers
import YumeCore

@MainActor
struct EcosystemSettingsPanel: View {
    @ObservedObject private var sync = EcosystemSync.shared
    @State private var consent = false
    @State private var includeLibrary = false
    @State private var picker = false
    @State private var error: String?
    @State private var confirmDisconnect = false
    @State private var deletionPreview: [LibrarySyncRecord]?
    @State private var confirmDeletions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SwiftUI.Label("Yume Sync · Автообмен", systemImage: "icloud.and.arrow.up")
                .font(.headline).accessibilityAddTraits(.isHeader)
            if sync.enabled {
                SwiftUI.Label(sync.readableScope ? "Личная папка подключена" : "Обмен приостановлен", systemImage: sync.readableScope ? "checkmark.circle" : "pause.circle")
                    .font(.subheadline.weight(.medium))
                if sync.readableScope, let date = sync.lastSuccess {
                    Text("Последний обмен: " + date.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                }
                if sync.readableScope {
                    Text("Других устройств по файлам: \(sync.devices) · Конфликты: \(sync.conflicts)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(sync.libraryEnabled ? "Прогресс, избранное, коллекции, статусы, история открытых глав и закладки с заметками." : "Только прогресс чтения и просмотра.")
                    .font(.subheadline)
                if sync.readableScope, let count = sync.mergedOpenedChapters {
                    Text("Уникальных открытых глав в общей истории: \(count)").font(.caption).foregroundStyle(.secondary)
                }
                if sync.busy { ProgressView("Обмен данными…") }
                Button { Task { await sync.sync(force: true, requireActive: false) } } label: { SwiftUI.Label("Синхронизировать сейчас", systemImage: "arrow.triangle.2.circlepath") }
                    .buttonStyle(.borderedProminent).disabled(sync.busy || sync.mediaActive || !sync.readableScope)
                if sync.readableScope, !sync.pendingDeletions.isEmpty {
                    Text("Удаления с других устройств: \(sync.pendingDeletions.count). Они не применяются без подтверждения.")
                        .font(.subheadline)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            ForEach(sync.pendingDeletions, id: \.key) { row in
                                Text(deletionLabel(row)).font(.caption).foregroundStyle(.secondary)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 180)
                    Button("Проверить и применить удаления", role: .destructive) {
                        deletionPreview = sync.pendingDeletions
                        confirmDeletions = true
                    }.buttonStyle(.bordered).disabled(sync.busy || !sync.readableScope)
                }
                Button("Отключить автообмен") { confirmDisconnect = true }
                    .buttonStyle(.bordered).disabled(sync.busy)
                Text("Чтобы изменить состав обмена или папку, сначала отключите автообмен. Опубликованные файлы останутся в папке.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Выберите одну личную папку (например, iCloud Drive) на обоих устройствах. Данные не шифруются самим Yume; не используйте публичную папку.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Toggle("Передавать также библиотеку и заметки", isOn: $includeLibrary)
                Toggle("Это моя история, мой аккаунт и личная папка. Разрешаю автоматический обмен.", isOn: $consent)
                Button { picker = true } label: { SwiftUI.Label("Подключить папку", systemImage: "folder.badge.plus") }
                    .buttonStyle(.borderedProminent).disabled(!consent)
                Text("Используйте один аккаунт на обоих устройствах. Гостевой режим также закрепляется за установкой.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !sync.message.isEmpty { Text(sync.message).font(.subheadline) }
            if let error { Text(error).font(.subheadline).foregroundStyle(.secondary) }
            Text("Автообмен при активном приложении примерно раз в минуту и после закрытия ридера/плеера. В фоне работа не гарантируется. CloudKit: не настроен в текущей подписи. Приватные источники, токены, скачанные файлы и суммарные счётчики активности не передаются.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fileImporter(isPresented: $picker, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            do {
                guard consent, let url = try result.get().first else { return }
                try sync.connect(url, includeLibrary: includeLibrary)
                error = nil
            } catch let failure { error = failure.localizedDescription }
        }
        .confirmationDialog("Отключить автообмен?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Отключить", role: .destructive) { sync.disconnect(); consent = false }
            Button("Отмена", role: .cancel) {}
        } message: { Text("Локальная библиотека и файлы в общей папке останутся без изменений.") }
        .confirmationDialog("Применить удаления с других устройств?", isPresented: $confirmDeletions, titleVisibility: .visible) {
            Button("Применить удаления", role: .destructive) {
                guard let approved = deletionPreview else { return }
                Task { await sync.sync(force: true, requireActive: false, approved: approved) }
                deletionPreview = nil
            }
            Button("Отмена", role: .cancel) { deletionPreview = nil }
        } message: { Text("Перед применением Yume ещё раз проверит записи и сохранит локальную контрольную копию.") }
    }

    private func deletionLabel(_ row: LibrarySyncRecord) -> String {
        let kind: String
        switch row.key.kind {
        case .favorite: kind = "Избранное"
        case .collection: kind = "Коллекция"
        case .personal: kind = "Личные метки"
        case .status: kind = "Статус"
        case .bookmark: kind = "Закладка"
        case .readHistory: kind = "История глав"
        }
        return "\(kind) · \(row.key.site.rawValue) · " + (sync.deletionNames[row.key] ?? String(row.key.identifier.prefix(8)))
    }
}

@MainActor
struct EcosystemHomeBanner: View {
    @ObservedObject private var sync = EcosystemSync.shared
    let visibleSite: String
    var body: some View {
        if sync.readableScope, ContinuitySite(rawValue: visibleSite) != nil, !sync.recent.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                SwiftUI.Label("Продолжить с другого устройства", systemImage: "arrow.left.arrow.right")
                    .font(.headline)
                ForEach(Array(sync.recent.prefix(3))) { record in
                    Button { sync.open(record) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: record.key.site == .anime ? "play.circle.fill" : "book.circle.fill").font(.title2)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(record.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                Text(detail(record)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    }.buttonStyle(.plain)
                }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        }
    }
    private func detail(_ record: ContinuityRecord) -> String {
        if let p = record.watching { return record.partLabel + " · " + WatchProgress.timeLabel(p.position) }
        if let r = record.reading {
            return record.partLabel + (record.key.site == .manga ? " · стр. \(r.position + 1)" : " · \(r.percent)%")
        }
        return record.partLabel
    }
}

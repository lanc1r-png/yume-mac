import SwiftUI
import UniformTypeIdentifiers
import YumeCore

private struct ContinuityExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw ContinuityError.invalidDocument }
        _ = try ContinuityEnvelope.decode(bytes)
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

@MainActor
struct ContinuitySettingsView: View {
    @ObservedObject private var ecosystem = EcosystemSync.shared
    private struct Preview {
        let url: URL
        let folder: Bool
        let scope: String
        let remote: [ContinuityEnvelope]
        let plan: ContinuityPlan
    }
    @State private var document: ContinuityExportDocument?
    @State private var exporting = false
    @State private var importing = false
    @State private var pickingFolder = false
    @State private var busy = false
    @State private var status = ""
    @State private var preview: Preview?
    @State private var lastSite: ContinuitySite?
    @State private var consent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SwiftUI.Label("Yume · Между устройствами", systemImage: "arrow.triangle.2.circlepath")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("Продолжайте аниме, мангу и ранобэ на другом устройстве через общий файл или личную папку, например в iCloud Drive.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Toggle("Это моя локальная история и личная папка", isOn: $consent)
            Text("История в этой версии хранится на устройстве, а не отдельно по аккаунтам. Используйте один аккаунт Yume на обоих устройствах: после первого обмена он закрепляется для этой установки. Данные в файле открыты для тех, у кого есть доступ к папке. Токены, скачанные файлы, избранное и приватные источники не передаются. Перед обменом закройте ридер и плеер.")
                .font(.caption)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 10) {
                Button { choose(folder: true) } label: { SwiftUI.Label("Синхронизировать через папку", systemImage: "folder.badge.gearshape") }
                Button { exportFile() } label: { SwiftUI.Label("Экспортировать прогресс", systemImage: "square.and.arrow.up") }
                Button { choose(folder: false) } label: { SwiftUI.Label("Импортировать прогресс", systemImage: "square.and.arrow.down") }
            }
            .buttonStyle(.bordered)
            .disabled(!consent || busy || preview != nil)
            if let preview {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Проверка изменений").font(.subheadline.weight(.semibold))
                    Text("Новых и более свежих: \(preview.plan.accepted.count) · Без изменений: \(preview.plan.unchanged) · Конфликты: \(preview.plan.conflicts)")
                        .font(.subheadline)
                    ForEach(Array(preview.plan.accepted.prefix(6))) { record in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.title).font(.subheadline.weight(.medium))
                            Text(record.partLabel).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if preview.plan.accepted.count > 6 {
                        Text("И ещё \(preview.plan.accepted.count - 6)").font(.caption)
                    }
                    Text("Конфликтующие записи не заменяются. Перед изменениями создаётся локальная контрольная копия.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button(preview.folder ? "Применить и опубликовать" : "Применить импорт") { apply(preview) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!consent || busy)
                    Button("Отмена", role: .cancel) { self.preview = nil }
                        .disabled(busy)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
            if busy { ProgressView("Проверка прогресса…") }
            if !status.isEmpty { Text(status).font(.subheadline) }
            if let site = lastSite {
                Button { ContinuityBridge.showHome(site) } label: { SwiftUI.Label("Открыть продолжение", systemImage: "play.circle") }
                    .buttonStyle(.bordered)
                    .disabled(busy)
            }
            Text("Ручной обмен до \(ContinuityEnvelope.maxRecords) последних записей. Удаления истории не синхронизируются; старый файл может вернуть запись при явном импорте.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .disabled(ecosystem.enabled)
        .fileImporter(isPresented: $importing, allowedContentTypes: pickingFolder ? [.folder] : [.json],
                      allowsMultipleSelection: false) { result in
            do {
                guard let url = try result.get().first else { return }
                read(url: url, folder: pickingFolder)
            } catch { status = error.localizedDescription }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: "Yume-Progress") { result in
            switch result {
            case .success: status = "Файл прогресса сохранён."
            case .failure(let error): status = error.localizedDescription
            }
            document = nil
        }
    }

    private func choose(folder: Bool) {
        guard consent else { return }
        pickingFolder = folder; status = ""; lastSite = nil; importing = true
    }

    private func exportFile() {
        do {
            guard consent else { return }
            let scope = try ContinuityBridge.scope()
            let data = try ContinuityBridge.envelope().encoded()
            try ContinuityBridge.bindScope(scope)
            document = ContinuityExportDocument(data: data)
            status = ""; exporting = true
        } catch { status = error.localizedDescription }
    }

    private func receive(url: URL, folder: Bool, scope: String) async throws -> [ContinuityEnvelope] {
        let own = ContinuityBridge.deviceID(for: scope)
        let remote = try await Task.detached(priority: .utility) {
            if folder { return try ContinuityFiles.readFolder(url, excluding: own) }
            return [try ContinuityFiles.readFile(url)]
        }.value
        guard try ContinuityBridge.scope() == scope, remote.allSatisfy({ $0.accountScope == scope }) else {
            throw ContinuityError.accountMismatch
        }
        return remote
    }

    private func read(url: URL, folder: Bool) {
        guard consent, !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let scope = try ContinuityBridge.scope()
                let remote = try await receive(url: url, folder: folder, scope: scope)
                let plan = ContinuityPlan.merge(local: try ContinuityBridge.snapshot(), remote: remote)
                preview = Preview(url: url, folder: folder, scope: scope, remote: remote, plan: plan)
                status = ""
            } catch { status = error.localizedDescription }
        }
    }

    private func apply(_ old: Preview) {
        guard consent, !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            var applied: Int?
            do {
                let remote = try await receive(url: old.url, folder: old.folder, scope: old.scope)
                let plan = ContinuityPlan.merge(local: try ContinuityBridge.snapshot(), remote: remote)
                guard plan == old.plan, remote == old.remote else {
                    preview = Preview(url: old.url, folder: old.folder, scope: old.scope, remote: remote, plan: plan)
                    status = ContinuityError.stalePreview.localizedDescription
                    return
                }
                guard consent else { return }
                try ContinuityBridge.bindScope(old.scope)
                let count = try ContinuityBridge.apply(plan.accepted)
                applied = count
                preview = nil
                lastSite = count > 0 ? plan.accepted.first?.key.site : nil
                if old.folder {
                    let envelope = try ContinuityBridge.envelope()
                    try await Task.detached(priority: .utility) { try ContinuityFiles.publish(envelope, to: old.url) }.value
                    status = "Локально применено: \(count). Файл этого устройства обновлён."
                } else {
                    status = "Импортировано: \(count)."
                }
            } catch {
                if let applied { status = "Локально применено: \(applied). Публикация не удалась: \(error.localizedDescription)" }
                else { status = error.localizedDescription }
            }
        }
    }
}

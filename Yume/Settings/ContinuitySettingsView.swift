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
    @State private var localExportURL: URL?
    @State private var localExportScope: String?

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
            .disabled(!consent || busy || preview != nil || ecosystem.mediaActive)
            Divider()
            Text("Папка приложения Yume").font(.subheadline.weight(.semibold))
            Text("Если системный выбор папки недоступен, создайте файл в Yume / Yume-Exchange. Это ручной обмен, не облачная синхронизация. На другом устройстве поместите файл под именем Yume-Progress-Incoming.json в эту папку и проверьте импорт.")
                .font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 10) {
                Button { exportLocal() } label: { SwiftUI.Label("Сохранить прогресс в папку Yume", systemImage: "internaldrive") }
                Button { readLocal() } label: { SwiftUI.Label("Проверить входящий файл в папке Yume", systemImage: "doc.badge.arrow.up") }
                if let url = localExportURL, consent, let scope = localExportScope, (try? ContinuityBridge.scope()) == scope {
                    ShareLink(item: url) { SwiftUI.Label("Поделиться сохранённым файлом", systemImage: "square.and.arrow.up") }
                }
            }
            .buttonStyle(.bordered)
            .disabled(!consent || busy || preview != nil || ecosystem.mediaActive)
            if ecosystem.enabled {
                Text("Отключите автообмен, чтобы выполнить ручной обмен.").font(.caption).foregroundStyle(.secondary)
            }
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
                        .disabled(!consent || busy || ecosystem.mediaActive)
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
        .frame(maxWidth: .infinity, alignment: .leading)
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
        guard consent, !ecosystem.enabled, !ecosystem.mediaActive, !ecosystem.busy else { return }
        pickingFolder = folder; status = ""; lastSite = nil; importing = true
    }

    private func exportFile() {
        do {
            guard consent, !ecosystem.enabled, !ecosystem.mediaActive, !ecosystem.busy else { return }
            let scope = try ContinuityBridge.scope()
            let data = try ContinuityBridge.envelope().encoded()
            try ContinuityBridge.bindScope(scope)
            document = ContinuityExportDocument(data: data)
            status = ""; exporting = true
        } catch { status = error.localizedDescription }
    }

    private func exportLocal() {
        guard consent, !busy, !ecosystem.enabled, !ecosystem.mediaActive, !ecosystem.busy else { return }
        busy = true; localExportURL = nil; localExportScope = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                let scope = try ContinuityBridge.scope()
                let envelope = try ContinuityBridge.envelope()
                let documents = BackupManager.autoURL.deletingLastPathComponent()
                try ContinuityBridge.bindScope(scope)
                let url = try await Task.detached(priority: .utility) {
                    try HubLocalFiles.writeProgress(envelope, documents: documents)
                }.value
                guard consent, (try? ContinuityBridge.scope()) == scope else {
                    status = "Файл создан локально до изменения разрешений. Поделиться им сейчас нельзя."
                    return
                }
                localExportURL = url; localExportScope = scope
                status = "Сохранён Yume-Exchange/" + HubLocalFiles.outboundName
            } catch {
                status = "Не удалось сохранить файл. Проверьте папку Yume; существующий файл другого аккаунта или повреждённый файл не заменяется."
            }
        }
    }

    private func readLocal() {
        guard consent, !busy, !ecosystem.enabled, !ecosystem.mediaActive, !ecosystem.busy else { return }
        do {
            let url = try HubLocalFiles.incoming(documents: BackupManager.autoURL.deletingLastPathComponent())
            read(url: url, folder: false)
        } catch {
            status = "В папке Yume-Exchange нет допустимого " + HubLocalFiles.inboundName
        }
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
        guard consent, !busy, !ecosystem.enabled, !ecosystem.mediaActive, !ecosystem.busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let scope = try ContinuityBridge.scope()
                let remote = try await receive(url: url, folder: folder, scope: scope)
                guard consent, !ecosystem.enabled, !ecosystem.mediaActive, !ecosystem.busy else { return }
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
                guard consent, !ecosystem.enabled, !ecosystem.mediaActive, !ecosystem.busy else { return }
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

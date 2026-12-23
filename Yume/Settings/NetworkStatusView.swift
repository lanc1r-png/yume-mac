import SwiftUI

/// Read-only, live local diagnostics. No URLs, queries, account data or logs.
struct NetworkStatusView: View {
    @State private var snapshot: SmartNetworkEngine.Snapshot?

    var body: some View {
        List {
            Section {
                if let snapshot {
                    if snapshot.hosts.isEmpty {
                        Label("Очередь пуста", systemImage: "checkmark.circle")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(snapshot.hosts) { host in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(host.id == "api.cdnlibs.org" ? "Общий Lib API" : host.id)
                                .font(.subheadline.weight(.semibold))
                            HStack {
                                Text("Активно: \(host.active)")
                                Spacer()
                                Text("В очереди: \(host.queued)")
                            }
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                            if let until = host.until {
                                Label("Ожидание до \(until.formatted(date: .omitted, time: .standard))", systemImage: "hourglass")
                                    .font(.footnote)
                                    .foregroundStyle(.orange)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                } else {
                    ProgressView()
                }
            } header: {
                Text("Состояние запросов")
            } footer: {
                Text("Все Lib-платформы используют общий API. Другие серверы изображений работают по своим ограничениям.")
            }
            if let snapshot {
                Section("За текущий запуск") {
                    metric("Запущено запросов", snapshot.sent)
                    metric("Объединено запросов", snapshot.joined)
                    metric("Ответов из кэша", snapshot.cacheHits)
                    metric("Ограничений HTTP 429", snapshot.rateLimits)
                }
                Section {
                    metric("Ответов API в памяти", snapshot.cacheEntries)
                    HStack {
                        Text("Размер")
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: Int64(snapshot.cacheBytes), countStyle: .memory))
                            .foregroundStyle(.secondary)
                    }
                    Button("Очистить кэш ответов API") {
                        Task {
                            await RequestGate.engine.clearMetadataCache()
                            self.snapshot = await RequestGate.engine.snapshot()
                        }
                    }
                    .disabled(snapshot.cacheEntries == 0)
                } header: {
                    Text("Кэш каталога")
                } footer: {
                    Text("Не удаляет сохранённые главы, изображения, избранное и прогресс чтения.")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Сеть и запросы")
        .task {
            while !Task.isCancelled {
                snapshot = await RequestGate.engine.snapshot()
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { break }
            }
        }
    }

    private func metric(_ title: String, _ value: Int) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value.formatted())
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }
}

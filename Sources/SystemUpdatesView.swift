import SwiftUI

@MainActor extension AppStore {
    func checkSystemUpdates(_ profile: ServerProfile) async {
        let id = profile.id
        guard selectedID == id, let config = sshConfiguration(profile),
              !sshBusy.contains(id), !linuxArchiveBusy.contains(id), !serverOperations.contains(id),
              panelUpdateRuns[id] == nil else { return }
        sshBusy.insert(id)
        systemUpdatesErrors.removeValue(forKey: id)
        defer { sshBusy.remove(id) }
        do {
            let snapshot = try await SSHTransport.systemUpdates(config)
            guard let current = profiles.first(where: { $0.id == id }),
                  sshConfiguration(current) == config else { return }
            systemUpdatesReports[id] = SystemUpdateObservation(snapshot: snapshot, checkedAt: Date())
        } catch {
            guard let current = profiles.first(where: { $0.id == id }),
                  sshConfiguration(current) == config else { return }
            systemUpdatesErrors[id] = "Не удалось получить сведения. " + error.localizedDescription
        }
    }
}

@MainActor struct SystemUpdatesCard: View {
    @EnvironmentObject var store: AppStore
    let profile: ServerProfile
    @State private var showPackages = false
    private var checking: Bool { store.sshBusy.contains(profile.id) }
    private var disabled: Bool {
        checking || store.linuxArchiveBusy.contains(profile.id) || store.serverOperations.contains(profile.id) || store.panelUpdateRuns[profile.id] != nil
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Системные сервисы", systemImage: "gearshape.2").font(.headline)
                Spacer()
                if store.sshConfiguration(profile) != nil {
                    Button("Проверить") { Task { await store.checkSystemUpdates(profile) } }.disabled(disabled)
                }
            }
            if store.sshConfiguration(profile) == nil {
                Text("Настройте SSH для проверки версий системных сервисов.").foregroundStyle(.secondary)
                Button("Настроить SSH…") { store.section = .ssh }
            } else {
                if checking { ProgressView().controlSize(.small) }
                if let error = store.systemUpdatesErrors[profile.id] {
                    Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                }
                if let observation = store.systemUpdatesReports[profile.id] {
                    if store.systemUpdatesErrors[profile.id] != nil {
                        Text("Показан предыдущий успешный результат.").font(.caption).foregroundStyle(.orange)
                    }
                    let snapshot = observation.snapshot
                    if snapshot.services.isEmpty {
                        Text("Из поддерживаемых сервисов ничего не обнаружено.").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(snapshot.services) { service in
                        Divider()
                        serviceRow(service)
                    }
                    Divider()
                    aptSection(snapshot)
                    Text("Проверено: " + observation.checkedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2).foregroundStyle(.secondary)
                } else if !checking {
                    Text("Проверка обнаружит службы и пакеты на выбранном сервере.").font(.caption).foregroundStyle(.secondary)
                }
                Text("Только чтение по SSH. Используется локальный индекс APT на сервере; без его обновления сведения могут быть устаревшими. Пакеты и службы не изменяются.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.panelCard()
    }
    private func serviceRow(_ service: SystemServiceUpdate) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center) {
                Label(service.title, systemImage: service.symbol).font(.subheadline.weight(.semibold))
                Spacer()
                if service.updateState == "available" {
                    StatusPill(label: "Обновление", tint: .blue)
                } else if service.updateState == "current" {
                    StatusPill(label: "По кешу актуально", tint: .green)
                } else {
                    StatusPill(label: "Не определено", tint: .secondary)
                }
            }
            HStack {
                Text(service.stateLabel).foregroundStyle(service.state == "failed" ? Color.orange : Color.secondary)
                if let unit = service.unit { Text("· " + unit).foregroundStyle(.secondary) }
            }.font(.caption).textSelection(.enabled)
            if let package = service.package {
                Text("APT · " + package).font(.caption2).foregroundStyle(.secondary)
                versionLine("Установлено", service.installed ?? "—")
                versionLine("Кандидат APT", service.candidate ?? "Нет сведений")
            } else {
                Text("В APT не найден. Версия и обновление проверяются отдельно.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private func versionLine(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 10)
            Text(value).font(.system(.caption, design: .monospaced)).multilineTextAlignment(.trailing).textSelection(.enabled)
        }.font(.caption)
    }
    @ViewBuilder private func aptSection(_ snapshot: SystemUpdateSnapshot) -> some View {
        HStack {
            Label("Системные пакеты APT", systemImage: "shippingbox").font(.subheadline.weight(.semibold))
            Spacer()
            if let count = snapshot.upgradableCount {
                StatusPill(label: "Доступно: \(count)", tint: count > 0 ? .blue : .secondary)
            }
        }
        if !snapshot.aptSupported {
            Text("На сервере не обнаружен APT. Другие менеджеры пакетов пока не поддерживаются.").font(.caption).foregroundStyle(.secondary)
        } else if !snapshot.aptMetadataPresent {
            Text("Индексы APT не обнаружены. Обновите их на сервере перед повторной проверкой.").font(.caption).foregroundStyle(.orange)
        } else {
            if let stamp = snapshot.aptUpdateStamp {
                Text("Отметка обновления индекса: " + Date(timeIntervalSince1970: stamp).formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
            } else {
                Text("Время последнего обновления индекса неизвестно.").font(.caption2).foregroundStyle(.secondary)
            }
            if snapshot.upgradableCount == nil {
                Text("Не удалось прочитать список обновляемых пакетов.").font(.caption).foregroundStyle(.orange)
            } else if !snapshot.packages.isEmpty {
                DisclosureGroup(isExpanded: $showPackages) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(snapshot.packages) { package in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(package.name).font(.caption.weight(.medium))
                                Text(package.installed + " → " + package.candidate).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if let count = snapshot.upgradableCount, count > snapshot.packages.count {
                            Text("Показаны первые \(snapshot.packages.count) из \(count) пакетов.").font(.caption2).foregroundStyle(.secondary)
                        }
                    }.padding(.top, 6)
                } label: { Text("Список пакетов").font(.caption) }
            } else {
                Text("По локальному индексу обновляемых пакетов нет.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

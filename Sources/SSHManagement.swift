import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct SSHObservation {
    let report: SSHReport
    let time: Date
}
struct SSHOperationLog: Identifiable {
    let id=UUID()
    let time=Date()
    let message: String
}

@MainActor extension AppStore {
    func sshConfiguration(_ profile: ServerProfile) -> SSHConfiguration? {
        guard let config=sshConfigurations[profile.id], config.panelAddress==profile.bindingAddress,config.valid,(profile.isPanel || config.host==profile.address) else{return nil}
        return config
    }
    func saveSSH(_ config: SSHConfiguration, profile: ServerProfile) throws {
        guard let existing=profiles.first(where:{$0.id==profile.id}),existing.sameLogin(as:profile),
              !sshBusy.contains(profile.id),!linuxArchiveBusy.contains(profile.id),!serverOperations.contains(profile.id),config.valid,(profile.isPanel || config.host==profile.address) else {
            throw SSHFailure.message("Проверьте параметры или дождитесь окончания операции.")
        }
        var copy=config;copy.panelAddress=profile.bindingAddress ?? ""
        clearLinux(profile.id)
        sshConfigurations[profile.id]=copy
        sshReports.removeValue(forKey:profile.id)
        sshLoadHistory.removeValue(forKey:profile.id)
        sshLog(profile.id,"SSH-параметры сохранены. Сначала выполните диагностику.")
    }
    func sshLog(_ id:UUID,_ message:String) {
        guard profiles.contains(where:{$0.id==id}) else{return}
        var items=sshLogs[id] ?? []
        items.insert(SSHOperationLog(message:message),at:0)
        sshLogs[id]=Array(items.prefix(30))
    }
    @discardableResult
    func rememberSSH(_ report: SSHReport, id: UUID) -> LoadSSHSnapshot {
        let now = Date()
        sshReports[id] = SSHObservation(report: report, time: now)
        let safe = LoadReportBuilder.sshSnapshot(report, capturedAt: now)
        var samples = sshLoadHistory[id] ?? []
        samples.append(safe)
        sshLoadHistory[id] = Array(samples.filter { $0.capturedAt >= now.addingTimeInterval(-86_400) }.suffix(24))
        return safe
    }

    // Capture only the selected profile, with independent SSH and API results.
    // A disconnected or failing source does not prevent a partial report.
    func captureLoadReport(_ profile: ServerProfile) async throws -> ServerLoadReport {
        let id = profile.id
        guard selectedID == id, !sshBusy.contains(id), !serverOperations.contains(id) else {
            throw AppError.message("Дождитесь окончания операции на выбранном сервере.")
        }
        sshBusy.insert(id)
        defer { sshBusy.remove(id) }
        let requested = Date()
        let config = sshConfiguration(profile)
        let client = connected && api?.profile.id == id ? api : nil
        let previous = (sshLoadHistory[id] ?? []).filter { $0.capturedAt >= requested.addingTimeInterval(-86_400) }
        let panel = LoadReportBuilder.panelSnapshot(status, capturedAt: lastUpdated)
        func series(_ source: [DashboardMetric:[MetricPoint]]) -> [LoadSeries] {
            DashboardMetric.allCases.compactMap { metric in
                let samples = (source[metric] ?? []).map { LoadSample(time: $0.date, value: $0.value) }
                return LoadReportBuilder.series(metric, samples: samples, at: requested)
            }
        }
        let local = series(localMetricHistory)
        let cached = series(metricHistory)
        // Independent, existing read-only overview endpoint. Never export its
        // raw response or error text (both can contain server identifiers).
        let historyTask = Task<(LoadSourceState, [LoadSeries]), Never> { @MainActor in
            guard let client else { return (.notConnected, []) }
            do {
                let raw = try await client.overviewHistory(bucket: DashboardRange.oneDay.rawValue)
                guard case .object = raw else { return (.unavailable, []) }
                let rows = LoadReportBuilder.history(raw, at: Date())
                return (rows.isEmpty ? .empty : .fresh, rows)
            } catch { return (.unavailable, []) }
        }
        let historyDeadline = Task {
            do { try await Task.sleep(nanoseconds: 20_000_000_000) }
            catch { return }
            historyTask.cancel()
        }
        defer { historyDeadline.cancel(); historyTask.cancel() }
        var sshData: SSHReport?
        var sshState: LoadSourceState = config == nil ? .notConfigured : .unavailable
        var fresh: LoadSSHSnapshot?
        if let config {
            do {
                let report = try await SSHTransport.diagnostic(config)
                sshData = report
                fresh = LoadReportBuilder.sshSnapshot(report, capturedAt: Date())
                sshState = .fresh
            } catch {
                // Generic state only in the export; no raw SSH stderr.
                sshState = .unavailable
            }
        }
        let (historyState, history) = await historyTask.value
        guard selectedID == id, let current = profiles.first(where: { $0.id == id }),
              current.sameLogin(as: profile), sshConfiguration(current) == config else {
            throw AppError.message("Профиль изменился во время сбора отчёта. Повторите на нужном сервере.")
        }
        if let sshData, let fresh {
            // Retain the actual measurement time, not the later history response time.
            sshReports[id] = SSHObservation(report: sshData, time: fresh.capturedAt)
            sshLoadHistory[id] = Array((previous + [fresh]).suffix(24))
            sshLog(id, "Собран разовый отчёт о нагрузке. Данные сервера не изменены.")
        } else if config != nil {
            // No old sample can be used as fresh permission for swap reset.
            sshReports.removeValue(forKey: id)
            sshLog(id, "Свежий SSH-замер недоступен. Отчёт содержит другие доступные данные.")
        }
        return ServerLoadReport(applicationVersion: AppVersion.display, requestedAt: requested, completedAt: Date(),
                                sshState: sshState, ssh: fresh, previousSSH: previous,
                                panel: panel, panelHistoryState: historyState, panelHistory: history,
                                cachedPanelHistory: cached, localPanelHistory: local)
    }

    func checkSSH(_ profile: ServerProfile) async {
        let id = profile.id
        guard selectedID == id, let config = sshConfiguration(profile),
              !sshBusy.contains(id), !serverOperations.contains(id) else { return }
        sshBusy.insert(id)
        defer { sshBusy.remove(id) }
        do {
            try await SSHTransport.check(config)
            guard let current = profiles.first(where: { $0.id == id }), sshConfiguration(current) == config else { return }
            sshLog(id, "SSH-подключение подтверждено. Авторизация по ключу успешна; данные сервера не изменены.")
        } catch {
            sshReports.removeValue(forKey: id)
            sshLog(id, error.localizedDescription)
        }
    }
    func diagnoseSSH(_ profile:ServerProfile) async {
        let id=profile.id
        guard selectedID==id,let config=sshConfiguration(profile),!sshBusy.contains(id),!serverOperations.contains(id) else {return}
        sshBusy.insert(id)
        sshReports.removeValue(forKey:id)
        defer {sshBusy.remove(id)}
        do {
            let report=try await SSHTransport.diagnostic(config)
            guard let current=profiles.first(where:{$0.id==id}),sshConfiguration(current)==config else{return}
            rememberSSH(report,id:id)
            sshLog(id,"SSH-диагностика получена. Данные не изменены.")
        } catch {sshLog(id,error.localizedDescription)}
    }
    func resetSwap(_ profile:ServerProfile) async {
        let id=profile.id
        guard profile.isPanel,selectedID==id,let config=sshConfiguration(profile),config.user != "root",
              let prior=sshReports[id],prior.report.blockReason==nil,
              Date().timeIntervalSince(prior.time)<60,!sshBusy.contains(id),beginSSHOperation(id) else {
            sshLog(id,"Очистка не запущена. Выполните свежую диагностику и проверьте состояние.")
            return
        }
        sshBusy.insert(id)
        defer {sshBusy.remove(id);endServerOperation(id)}
        sshLog(id,"Повторная проверка памяти перед очисткой…")
        do {
            let fresh=try await SSHTransport.diagnostic(config)
            rememberSSH(fresh,id:id)
            if let reason=fresh.blockReason {sshLog(id,"Операция отменена: "+reason);return}
            guard selectedID==id,let current=profiles.first(where:{$0.id==id}),sshConfiguration(current)==config else {
                sshLog(id,"Операция отменена: выбран другой сервер.");return
            }
            sshLog(id,"Запрос к ограниченной службе systemd. Не запускайте повторно.")
            // Once launched, systemd continues independently of the SSH connection.
            do {
                try await SSHTransport.reset(config)
                let after=try await SSHTransport.diagnostic(config)
                rememberSSH(after,id:id)
                if after.swaps.contains(where:{$0.path=="/swapfile" && $0.kind=="file"}), after.unitState=="inactive", after.unitResult=="success" {
                    sshLog(id,"Служба подтвердила завершение. Swap активен. Использовано: "+bytes(Double(after.swapUsed)*1024)+".")
                } else {
                    sshLog(id,"ВНИМАНИЕ: состояние swap не подтверждено. Проверьте сервер вручную.")
                }
            } catch {
                sshReports.removeValue(forKey:id)
                sshLog(id,"Результат не подтверждён: "+error.localizedDescription+" Проверьте состояние службы и swap; не повторяйте вслепую.")
            }
        } catch {
            sshReports.removeValue(forKey:id)
            sshLog(id,"Проверка не завершена; очистка не запущена. "+error.localizedDescription)
        }
        if selectedID==id,connected {await refreshStatus()}
    }
}

@MainActor struct SSHManagementView: View {
    @EnvironmentObject var store:AppStore
    @State private var editing=false
    @State private var confirmation:ServerProfile?
    @State private var exportingLoad = false
    @State private var loadExportMessage: String?
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                if let profile=store.selected {
                    header(profile)
                    if let loadExportMessage {
                        Text(loadExportMessage).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if let config=store.sshConfiguration(profile) {
                        connectionCard(profile,config:config)
                        if let observation=store.sshReports[profile.id] {
                            reportCards(profile,observation:observation)
                        }
                        operationLog(profile)
                    } else {
                        VStack(alignment:.leading,spacing:12) {
                            Label("SSH не настроен",systemImage:"terminal").font(.headline)
                            Text("Подключите SSH для диагностики памяти и процессов. Работа панели через HTTPS не изменится.").foregroundStyle(.secondary)
                            Button("Настроить SSH…"){editing=true}.buttonStyle(.borderedProminent)
                        }.panelCard()
                    }
                    Text("Для чтения метрик достаточно обычного SSH-ключа. Очистка требует отдельного серверного помощника; инструкции в документации проекта.").font(.caption).foregroundStyle(.secondary)
                    Link("Инструкция по SSH",destination:URL(string:"https://github.com/goyongsu/3xuist/blob/main/Documentation/SSH.ru.md")!)
                } else {
                    ContentUnavailableView("Выберите сервер",systemImage:"server.rack",description:Text("Настройки SSH хранятся отдельно для каждой панели."))
                }
            }.padding(20)
        }
        .sheet(isPresented:$editing) {
            if let profile=store.selected {
                SSHProfileEditor(profile:profile,config:store.sshConfiguration(profile) ?? initialConfig(profile))
            }
        }
        .alert("Очистить файл подкачки?",isPresented:Binding(get:{confirmation != nil},set:{if !$0{confirmation=nil}})) {
            Button("Отмена",role:.cancel){confirmation=nil}
            Button("Начать очистку",role:.destructive){
                if let profile=confirmation {confirmation=nil;Task{await store.resetSwap(profile)}}
            }
        } message:{
            Text("Сервер «"+(confirmation?.name ?? "")+"». Перед операцией память будет проверена повторно. Возможны задержки и разрыв связи; очистка не устраняет причину роста памяти. Служба восстановит /swapfile при возможности.")
        }
    }
    private func initialConfig(_ profile:ServerProfile)->SSHConfiguration {
        var config=SSHConfiguration()
        config.host=profile.baseURL?.host ?? ""
        return config
    }
    private func header(_ profile: ServerProfile) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Управление сервером").font(.title2.weight(.semibold))
                Text(profile.name+" · SSH").foregroundStyle(.secondary)
            }
            Spacer()
            if exportingLoad { ProgressView().controlSize(.small) }
            Button {
                Task { await exportLoadReport(profile) }
            } label: {
                Label("Сохранить отчёт о нагрузке…", systemImage: "square.and.arrow.down")
            }
            .disabled(exportingLoad || store.sshBusy.contains(profile.id) || store.serverOperations.contains(profile.id))
            .help("Свежий SSH-замер и доступная история панели за 24 часа. JSON без адресов, логинов, ключей и клиентских данных.")
        }
    }

    private func exportLoadReport(_ profile: ServerProfile) async {
        guard !exportingLoad else { return }
        exportingLoad = true
        loadExportMessage = "Собираем данные о нагрузке…"
        defer { exportingLoad = false }
        do {
            let report = try await store.captureLoadReport(profile)
            guard store.selectedID == profile.id else {
                loadExportMessage = "Отчёт отменён: выбран другой сервер."
                return
            }
            let data = try report.encoded()
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "3xuist-load-report-" + formatter.string(from: report.requestedAt) + ".json"
            panel.allowedContentTypes = [.json]
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else {
                loadExportMessage = nil
                return
            }
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            let partial = report.sshState != .fresh || report.panelHistoryState != .fresh
            loadExportMessage = (partial ? "Частичный отчёт сохранён: " : "Отчёт сохранён: ") + url.lastPathComponent
        } catch { loadExportMessage = "Не удалось сохранить отчёт: " + error.localizedDescription }
    }

    private func connectionCard(_ profile:ServerProfile,config:SSHConfiguration)->some View {
        let busy=store.sshBusy.contains(profile.id)
        return VStack(alignment:.leading,spacing:10) {
            HStack {
                Label("SSH-подключение",systemImage:"terminal").font(.headline)
                Spacer()
                Button("Настроить…"){editing=true}.disabled(busy || store.serverOperations.contains(profile.id))
            }
            Text(config.destination).font(.system(.body,design:.monospaced)).textSelection(.enabled)
            Label(config.usesKeychain ? "Выбранный ключ · macOS Keychain / SSH-agent" : "SSH-agent / стандартные ключи",
                  systemImage: config.usesKeychain ? "key.horizontal" : "key")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button {Task{await store.diagnoseSSH(profile)}} label: {Label("Диагностика",systemImage:"waveform.path.ecg")}
                    .buttonStyle(.borderedProminent).disabled(busy || store.serverOperations.contains(profile.id))
                Button {Task{await store.checkSSH(profile)}} label: {Label("Проверить SSH",systemImage:"checkmark.shield")}
                    .disabled(busy || store.serverOperations.contains(profile.id))
                    .help("Проверка соединения и авторизации без изменения сервера.")
                if busy {ProgressView().controlSize(.small);Text("Выполняется…").font(.caption).foregroundStyle(.secondary)}
                Spacer()
            }
        }.panelCard()
    }
    private func reportCards(_ profile:ServerProfile,observation:SSHObservation)->some View {
        let r=observation.report
        return VStack(alignment:.leading,spacing:12) {
            HStack {
                Label("Память",systemImage:"memorychip").font(.headline)
                Spacer()
                Text(observation.time.formatted(date:.omitted,time:.standard)).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing:12) {
                metric("Доступная RAM",kiB(r.available),detail:"Из "+kiB(r.total),tint:.primary)
                metric("Подкачка",r.swapTotal>0 ? percent(Double(r.swapUsed)*100/Double(r.swapTotal)):"—",detail:kiB(r.swapUsed)+" / "+kiB(r.swapTotal),tint:.accentColor)
            }
            HStack(spacing:12) {
                metric("Чтение swap",rateText(r.swapIn),detail:"Среднее за 1,5 с",tint:.primary)
                metric("Запись swap",rateText(r.swapOut),detail:"Среднее за 1,5 с",tint:.primary)
            }
            HStack(spacing:12) {
                metric("PSI · some",percent(r.psiSome),detail:"Последние 10 с",tint:.primary)
                metric("PSI · full",percent(r.psiFull),detail:"Последние 10 с",tint:.primary)
                metric("Swappiness",r.swappiness.map{String($0)} ?? "—",detail:"Текущее значение",tint:.primary)
            }
            swapControls(profile,observation:observation)
            processCard(r)
        }
    }
    private func metric(_ title:String,_ value:String,detail:String,tint:Color)->some View {
        VStack(alignment:.leading,spacing:5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold)).foregroundStyle(tint).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(detail).font(.caption2).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity,alignment:.leading).panelCard()
    }
    private func swapControls(_ profile:ServerProfile,observation:SSHObservation)->some View {
        let report=observation.report
        return TimelineView(.periodic(from:Date(),by:5)) { timeline in
            let stale=timeline.date.timeIntervalSince(observation.time)>=60
            let reason=stale ? "Диагностика устарела, обновите показатели.":report.blockReason
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    Label("Подкачка · управление",systemImage:"arrow.left.arrow.right").font(.headline)
                    Spacer()
                    Button("Очистить…"){confirmation=profile}.disabled(reason != nil || store.sshBusy.contains(profile.id) || store.serverOperations.contains(profile.id) || store.panelUpdateRuns[profile.id] != nil || store.busy)
                }
                ForEach(report.swaps) { swap in
                    HStack {Text(swap.path).font(.caption.monospaced());Spacer();Text(kiB(swap.usedKiB)+" / "+kiB(swap.sizeKiB)).font(.caption.monospacedDigit())}
                }
                if report.swaps.isEmpty {Text("Активных областей swap нет.").font(.caption)}
                LabeledContent("Порог RAM для очистки",value:kiB(report.required)).font(.caption)
                LabeledContent("Помощник очистки",value:report.helperReady ? (report.unitState == "inactive" ? "Готов" : report.unitState) : "Не готов").font(.caption)
                if !report.helperReady {
                    if store.sshConfiguration(profile)?.user == "root" {
                        Text("Root-подключение доступно для диагностики, но не для очистки.").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("Серверный помощник не установлен или у SSH-пользователя нет нужных разрешений. Для диагностики он не требуется.").font(.caption).foregroundStyle(.secondary)
                    }
                    Link("Как настроить очистку swap…", destination: URL(string:"https://github.com/goyongsu/3xuist/blob/main/Documentation/SSH.ru.md")!)
                        .font(.caption)
                }
                Text(reason ?? "Предварительные проверки пройдены. Сервер повторит их перед операцией.").font(.caption).foregroundStyle(.secondary)
            }.panelCard()
        }
    }
    private func processCard(_ report:SSHReport)->some View {
        let rows=report.processes.sorted{a,b in
            if a.isService != b.isService {return a.isService}
            return a.rssKiB>b.rssKiB
        }
        return VStack(alignment:.leading,spacing:8) {
            Label("Процессы",systemImage:"cpu").font(.headline)
            HStack {
                Text("Процесс").frame(maxWidth:.infinity,alignment:.leading)
                Text("RSS").frame(width:85,alignment:.trailing)
                Text("Swap").frame(width:85,alignment:.trailing)
                Text("Потоки").frame(width:60,alignment:.trailing)
            }.font(.caption).foregroundStyle(.secondary)
            Divider()
            ForEach(rows) {p in
                HStack {
                    VStack(alignment:.leading,spacing:3) {
                        Text(p.name).font(.callout.weight(p.isService ? .semibold:.regular)).lineLimit(1)
                        Text("PID "+String(p.pid)).font(.caption2).foregroundStyle(.secondary)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                    Text(kiB(p.rssKiB)).frame(width:85,alignment:.trailing)
                    Text(p.swapKiB.map(kiB) ?? "—").frame(width:85,alignment:.trailing)
                    Text(p.threads.map{String($0)} ?? "—").frame(width:60,alignment:.trailing)
                }.font(.caption.monospacedDigit())
                if p.id != rows.last?.id {Divider().opacity(0.5)}
            }
            Text("Показаны крупнейшие доступные процессы и Xray/3x-ui. RSS включает общие страницы; значения не суммируются. Права ОС могут ограничивать видимость.").font(.caption2).foregroundStyle(.secondary)
        }.panelCard()
    }
    private func operationLog(_ profile:ServerProfile)->some View {
        VStack(alignment:.leading,spacing:7) {
            Label("Журнал SSH",systemImage:"list.bullet.rectangle").font(.headline)
            ForEach(store.sshLogs[profile.id] ?? []) { entry in
                VStack(alignment:.leading,spacing:4) {
                    Text(entry.time.formatted(date:.omitted,time:.standard)).font(.caption2).foregroundStyle(.secondary)
                    Text(entry.message).font(.caption).textSelection(.enabled)
                }
                Divider()
            }
            if (store.sshLogs[profile.id] ?? []).isEmpty {Text("Операций пока нет.").font(.caption).foregroundStyle(.secondary)}
        }.panelCard()
    }
    private func kiB(_ value:Int64)->String {bytes(Double(value)*1024)}
    private func rateText(_ value:Double?)->String {value.map{bytes($0)+"/с"} ?? "—"}
}

@MainActor private struct SSHProfileEditor:View {
    @EnvironmentObject var store:AppStore
    @Environment(\.dismiss) private var dismiss
    let profile:ServerProfile
    @State var config:SSHConfiguration
    @State private var error:String?
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text("SSH · "+profile.name).font(.title2.weight(.semibold))
            Form {
                TextField("Адрес сервера",text:$config.host)
                TextField("Порт",value:$config.port,format:.number.grouping(.never))
                TextField("Пользователь",text:$config.user)
                HStack {
                    TextField("Путь к приватному ключу (необязательно)",text:$config.identityPath)
                    Button("Выбрать…"){chooseKey()}
                }
                Text("Для выбранного приватного ключа системный OpenSSH может использовать сохранённую passphrase из macOS Keychain. Если путь не указан, используются SSH-agent и стандартные ключи. Хост должен быть подтверждён в ~/.ssh/known_hosts.").font(.caption).foregroundStyle(.secondary)
                Text("Если passphrase ещё не сохранена, один раз добавьте ключ в системном Терминале через ssh-add --apple-use-keychain. Приложение не копирует приватный ключ и не получает passphrase.").font(.caption).foregroundStyle(.secondary)
                Text("Для очистки используйте отдельного непривилегированного пользователя и ограниченный помощник. Root допустим для диагностики, но не для очистки.").font(.caption).foregroundStyle(.secondary)
            }.formStyle(.grouped)
            if let error {Text(error).font(.caption).foregroundStyle(.orange)}
            HStack {
                if store.sshConfiguration(profile) != nil {
                    Button("Удалить SSH",role:.destructive) {
                        store.sshConfigurations.removeValue(forKey:profile.id)
                        store.sshReports.removeValue(forKey:profile.id)
                        store.sshLogs.removeValue(forKey:profile.id)
                        store.sshLoadHistory.removeValue(forKey:profile.id)
                        dismiss()
                    }.disabled(store.sshBusy.contains(profile.id) || store.serverOperations.contains(profile.id))
                }
                Spacer()
                Button("Отмена"){dismiss()}
                Button("Сохранить") {
                    do {try store.saveSSH(config,profile:profile);dismiss()}
                    catch {self.error=error.localizedDescription}
                }.buttonStyle(.borderedProminent).disabled(!config.valid)
            }
        }.padding(20).frame(width:560)
    }
    private func chooseKey() {
        let picker=NSOpenPanel()
        picker.canChooseFiles=true;picker.canChooseDirectories=false;picker.allowsMultipleSelection=false
        picker.directoryURL=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        picker.showsHiddenFiles=true
        if picker.runModal() == .OK, let url = picker.url { config.identityPath = url.path }
    }
}

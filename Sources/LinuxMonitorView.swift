import SwiftUI
import Charts
import AppKit
import UniformTypeIdentifiers

@MainActor extension AppStore {
    func refreshLinux(_ profile:ServerProfile) async {
        let id=profile.id
        guard selectedID==id,!profile.isPanel,!linuxPaused.contains(id),
              let config=sshConfiguration(profile),!sshBusy.contains(id) else {return}
        sshBusy.insert(id)
        defer {sshBusy.remove(id)}
        do {
            let sample=try await SSHTransport.linuxSnapshot(config,telegram:profile.serverKind == .telegram)
            guard !Task.isCancelled,selectedID==id,!linuxPaused.contains(id),
                  let current=selected,current.sameLogin(as:profile),sshConfiguration(current)==config else{return}
            let prior=linuxObservations[id]?.snapshot
            var rates:[String:Double]=[:]
            if let prior,sample.uptime>prior.uptime {
                for service in sample.services {
                    if let rate=service.cpuRate(previous:prior.services.first{$0.id==service.id},elapsed:sample.time-prior.time) {
                        rates[service.id]=rate
                    }
                }
            }
            linuxObservations[id]=LinuxObservation(snapshot:sample,receivedAt:Date(),serviceCPU:rates)
            var recent=linuxRecent[id] ?? []
            recent.removeAll{$0.time==sample.time};recent.append(sample)
            linuxRecent[id]=Array(recent.filter{$0.time>=sample.time-86400}.suffix(240))
            linuxErrors.removeValue(forKey:id)
        } catch {
            if !Task.isCancelled,selectedID==id,!linuxPaused.contains(id),let current=selected,sshConfiguration(current)==config {
                linuxErrors[id]=error.localizedDescription
            }
        }
    }
    func refreshLinuxArchive(_ profile:ServerProfile) async {
        let id=profile.id
        guard selectedID==id,!profile.isPanel,!linuxPaused.contains(id),
              let config=sshConfiguration(profile),!linuxArchiveBusy.contains(id) else{return}
        linuxArchiveBusy.insert(id);defer{linuxArchiveBusy.remove(id)}
        do {
            let archive=try await SSHTransport.linuxArchive(config)
            guard !Task.isCancelled, selectedID==id,!linuxPaused.contains(id),let current=selected,
                  current.sameLogin(as:profile),sshConfiguration(current)==config else{return}
            linuxArchives[id]=archive;linuxArchiveErrors.removeValue(forKey:id)
        }catch {
            if !Task.isCancelled,selectedID==id,let current=selected,sshConfiguration(current)==config {
                linuxArchiveErrors[id]="Не удалось прочитать архив sysstat."
            }
        }
    }
}

@MainActor struct LinuxMonitorView:View {
    @EnvironmentObject var store:AppStore
    let profile:ServerProfile
    let edit:()->Void
    @State private var range:DashboardRange = .oneDay
    @State private var showArchive=true
    @State private var exporting=false
    @State private var exportMessage:String?
    @State private var servicesExpanded=false
    @State private var graphedService=""
    private var id:UUID {profile.id}
    private var observation:LinuxObservation? {store.linuxObservations[id]}
    private var snapshot:LinuxSnapshot? {observation?.snapshot}
    private var configured:Bool {store.sshConfiguration(profile) != nil}
    private var paused:Bool {store.linuxPaused.contains(id)}
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                header
                if let error=store.linuxErrors[id] {
                    Label(error,systemImage:"exclamationmark.triangle").font(.caption).foregroundStyle(.orange).textSelection(.enabled).panelCard()
                }
                if !configured {
                    VStack(alignment:.leading,spacing:12) {
                        Label("SSH не настроен",systemImage:"terminal").font(.headline)
                        Text("Укажите пользователя и ключ SSH. Панель 3x-ui не требуется.").foregroundStyle(.secondary)
                        Button("Настроить SSH…",action:edit).buttonStyle(.borderedProminent)
                    }.panelCard()
                } else if let snapshot {
                    metrics(snapshot)
                    serviceCard(snapshot)
                    historyCard
                } else {
                    VStack(alignment:.leading,spacing:8) {
                        if store.sshBusy.contains(id) {ProgressView().controlSize(.small)}
                        Text(paused ? "Мониторинг приостановлен.":"Ожидание первого SSH-замера.").foregroundStyle(.secondary)
                    }.frame(maxWidth:.infinity,alignment:.leading).panelCard()
                }
                if let exportMessage {Text(exportMessage).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)}
            }.padding(20)
        }
        .task(id:paused) {
            guard configured,!paused else{return}
            while !Task.isCancelled {
                await store.refreshLinux(profile)
                do {try await Task.sleep(nanoseconds:30_000_000_000)} catch {return}
            }
        }
        .task(id:paused) {
            guard configured,!paused else{return}
            if store.linuxArchives[id]==nil {await store.refreshLinuxArchive(profile)}
            while !Task.isCancelled {
                do {try await Task.sleep(nanoseconds:600_000_000_000)} catch {return}
                await store.refreshLinuxArchive(profile)
            }
        }
    }
    private var header:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(alignment:.top) {
                VStack(alignment:.leading,spacing:4) {
                    Text(profile.name).font(.largeTitle.weight(.semibold))
                    Text(profile.serverKind.title+" · SSH · только чтение").font(.caption).foregroundStyle(.secondary)
                    if let config=store.sshConfiguration(profile) {
                        Text(config.destination).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if paused {StatusPill(label:"Пауза",tint:.gray)}
                else if store.linuxErrors[id] != nil {StatusPill(label:"Нет связи",tint:.orange)}
                else if observation != nil {StatusPill(label:"Подключено",tint:.green)}
                if store.sshBusy.contains(id) {ProgressView().controlSize(.small)}
            }
            HStack {
                Button("Настроить SSH…",action:edit).disabled(store.sshBusy.contains(id) || store.linuxArchiveBusy.contains(id))
                if configured {
                    Button(paused ? "Продолжить":"Пауза") {
                        if paused {store.linuxPaused.remove(id)} else {store.linuxPaused.insert(id)}
                    }
                    Button {Task{await store.refreshLinux(profile)}} label:{Label("Обновить",systemImage:"arrow.clockwise")}
                        .disabled(paused || store.sshBusy.contains(id))
                    Button {Task{await export()}} label:{Label("Скачать отчёт…",systemImage:"square.and.arrow.up")}
                        .disabled(paused || exporting || store.sshBusy.contains(id))
                }
                Spacer()
                if let o=observation {
                    Text("Замер: "+o.receivedAt.formatted(date:.omitted,time:.standard)).font(.caption).foregroundStyle(.secondary)
                }
            }
            if paused || store.linuxErrors[id] != nil {
                Text("Показаны последние доступные данные, а не текущий статус сервера.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private func metrics(_ s:LinuxSnapshot)->some View {
        VStack(spacing:12) {
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:12),count:4),spacing:12) {
                metric("ЦП",percent(s.cpu),detail:s.cores.map{String($0)+" потоков"} ?? "—",symbol:"cpu")
                metric("Память",percent(s.memoryPercent),detail:bytes(s.memoryUsed)+" / "+bytes(s.memoryTotal),symbol:"memorychip")
                metric("Подкачка",s.swapTotal>0 ? percent(s.swapPercent):"Нет",detail:bytes(s.swapUsed)+" / "+bytes(s.swapTotal),symbol:"arrow.left.arrow.right")
                metric("Диск /",percent(s.diskPercent),detail:"Доступно "+bytes(s.diskAvailable),symbol:"internaldrive")
            }
            HStack(spacing:12) {
                metric("Отправка",s.netUp.map{bytes($0)+"/с"} ?? "—",detail:"Без loopback",symbol:"arrow.up")
                metric("Приём",s.netDown.map{bytes($0)+"/с"} ?? "—",detail:"Без loopback",symbol:"arrow.down")
                metric("Время работы",duration(s.uptime),detail:"С момента загрузки",symbol:"clock")
            }
            HStack(spacing:12) {
                metric("Сокеты TCP",s.tcpSockets.map{String($0)} ?? "—",detail:"Весь сервер",symbol:"network")
                metric("Сокеты UDP",s.udpSockets.map{String($0)} ?? "—",detail:"Весь сервер",symbol:"network")
                metric("PSI памяти",percent(s.psiSome),detail:"OOM: "+(s.oomKills.map{String($0)} ?? "—")+" с загрузки",symbol:"memorychip")
            }
            swapFooter(s)
        }
    }
    // Keep formatting outside SwiftUI's result builder. The old chained
    // Optional.map / String + expression exceeds the Intel Release solver budget.
    private func swapFooter(_ snapshot: LinuxSnapshot) -> some View {
        let read: String = snapshot.swapIn.map { bytes($0) + "/с" } ?? "—"
        let write: String = snapshot.swapOut.map { bytes($0) + "/с" } ?? "—"
        let swappiness: String = snapshot.swappiness.map { String($0) } ?? "—"
        let ioText: String = "Swap I/O: \(read) ↓ / \(write) ↑"
        let swappinessText: String = "Swappiness: \(swappiness)"
        return HStack {
            Text(ioText)
            Spacer()
            Text(swappinessText)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    private func metric(_ title:String,_ value:String,detail:String,symbol:String)->some View {
        VStack(alignment:.leading,spacing:5) {
            Label(title,systemImage:symbol).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
            Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
        }.frame(maxWidth:.infinity,alignment:.leading).panelCard()
    }
    private func duration(_ seconds:Double)->String {
        let n=Int(min(max(0,seconds),Double(Int32.max)))
        return "\(n/86400) д. \((n%86400)/3600) ч. \((n%3600)/60) мин."
    }
    private func serviceCard(_ s:LinuxSnapshot)->some View {
        VStack(alignment:.leading,spacing:10) {
            Label("Службы systemd",systemImage:"server.rack").font(.headline)
            if s.services.isEmpty {Text("Поддерживаемые службы не обнаружены или недоступны.").font(.caption).foregroundStyle(.secondary)}
            ForEach(s.services.filter{!$0.isTimer && ($0.kind != "oneshot" || servicesExpanded)}) {service in
                VStack(alignment:.leading,spacing:6) {
                    HStack {
                        VStack(alignment:.leading,spacing:3) {
                            Text(service.title).font(.headline)
                            Text(service.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        Spacer()
                        StatusPill(label:service.statusLabel,tint:service.state=="failed" ? .red : (service.state=="active" ? .green:.gray))
                    }
                    HStack(spacing:12) {
                        serviceValue("CPU",percent(observation?.serviceCPU[service.id]))
                        serviceValue("RAM",service.memoryBytes.map(bytes) ?? "—")
                        serviceValue("Задачи",service.tasks.map{String(format:"%.0f",$0)} ?? "—")
                        serviceValue("Рестарты",service.restarts.map{String(format:"%.0f",$0)} ?? "—")
                    }
                    if let started=service.started {Text("Запуск: "+started).font(.caption2).foregroundStyle(.secondary)}
                }
                Divider()
            }
            if s.services.contains(where:{$0.kind=="oneshot"}) {
                Toggle("Показывать вспомогательные службы",isOn:$servicesExpanded).toggleStyle(.switch).font(.caption)
            }
            if let timer=s.services.first(where:{$0.isTimer}) {
                Label(timer.title,systemImage:"calendar.badge.clock").font(.subheadline.weight(.semibold))
                LabeledContent("Последний запуск",value:timer.lastTrigger ?? "—").font(.caption)
                LabeledContent("Следующий запуск",value:timer.nextTrigger ?? "—").font(.caption)
            }
            Text("CPU службы — % одного ядра, после двух замеров; RAM и задачи — показатели всей группы systemd.").font(.caption2).foregroundStyle(.secondary)
            let running=s.services.filter{!$0.isTimer && $0.kind != "oneshot"}
            if !running.isEmpty {
                DisclosureGroup("Графики служб") {
                    Picker("Служба",selection:$graphedService) {
                        Text("Выберите службу").tag("")
                        ForEach(running){Text($0.title).tag($0.id)}
                    }
                    if !graphedService.isEmpty {serviceHistory(graphedService)}
                }.onAppear {if graphedService.isEmpty {graphedService=running.first?.id ?? ""}}
            }
            if profile.serverKind == .telegram {
                Divider()
                Label("Статистика MTProxy",systemImage:"chart.bar").font(.subheadline.weight(.semibold))
                if s.statsState=="available" {
                    ForEach(s.stats.keys.sorted(),id:\.self) {key in
                        LabeledContent(key,value:String(format:"%.0f",s.stats[key] ?? 0)).font(.caption)
                    }
                    Text("Счётчики движка, не количество уникальных пользователей.").font(.caption2).foregroundStyle(.secondary)
                } else {
                    Text("HTTP-статистика не доступна. Основной SSH-мониторинг продолжает работать.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }.panelCard()
    }
    private struct ServicePoint:Identifiable {
        let date:Date
        let memory:Double?
        let cpu:Double?
        var id:Date {date}
    }
    private func servicePoints(_ unit:String)->[ServicePoint] {
        let samples=store.linuxRecent[id] ?? []
        return samples.indices.compactMap { i in
            let sample=samples[i]
            guard let service=sample.services.first(where:{$0.id==unit}) else{return nil}
            let prior=i>0 ? samples[i-1]:nil
            let rate=prior.flatMap{p in
                service.cpuRate(previous:p.services.first{$0.id==unit},elapsed:sample.time-p.time)
            }
            return ServicePoint(date:sample.date,memory:service.memoryBytes.map{$0/1_048_576},cpu:rate)
        }
    }
    private func serviceHistory(_ unit:String)->some View {
        let points=servicePoints(unit)
        return VStack(alignment:.leading,spacing:6) {
            Text("CPU, % одного ядра").font(.caption).foregroundStyle(.secondary)
            Chart(points) {p in
                if let value=p.cpu {LineMark(x:.value("Время",p.date),y:.value("CPU",value)).foregroundStyle(Color.accentColor)}
            }.frame(height:90)
            Text("Память, МиБ").font(.caption).foregroundStyle(.secondary)
            Chart(points) {p in
                if let value=p.memory {LineMark(x:.value("Время",p.date),y:.value("RAM",value)).foregroundStyle(Color.teal)}
            }.frame(height:90)
            Text("Графики службы сохраняются в текущем сеансе. После перезапуска службы счётчик CPU начинается заново.").font(.caption2).foregroundStyle(.secondary)
        }
    }
    private func serviceValue(_ title:String,_ value:String)->some View {
        VStack(alignment:.leading,spacing:3) {Text(title).font(.caption2).foregroundStyle(.secondary);Text(value).font(.callout.weight(.medium)).monospacedDigit()}
            .frame(maxWidth:.infinity,alignment:.leading)
    }
    private var historyCard:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Label("История нагрузки",systemImage:"chart.xyaxis.line").font(.headline)
                Spacer()
                Picker("Источник",selection:$showArchive) {Text("Sysstat").tag(true);Text("Текущие замеры").tag(false)}
                    .labelsHidden().pickerStyle(.segmented).frame(maxWidth:230)
                Picker("Период",selection:$range) {ForEach(DashboardRange.allCases){Text($0.label).tag($0)}}.labelsHidden().frame(width:100)
                Button {Task{await store.refreshLinuxArchive(profile)}} label:{Image(systemName:"arrow.clockwise")}
                    .disabled(paused || store.linuxArchiveBusy.contains(id)).help("Перечитать архив")
                if store.linuxArchiveBusy.contains(id) {ProgressView().controlSize(.small)}
            }
            if let error=store.linuxArchiveErrors[id],showArchive {Text(error).font(.caption).foregroundStyle(.orange)}
            let source = showArchive ? (store.linuxArchives[id]?.points ?? []) : (store.linuxRecent[id] ?? []).map(\.point)
            let end=Date().timeIntervalSince1970
            let rows=source.filter{$0.time>=end-range.duration && $0.time<=end+60}
            if rows.isEmpty {
                Text(showArchive ? "Нет данных sysstat за выбранный период. Попробуйте увеличить период.":"История появится после первых замеров.").font(.caption).foregroundStyle(.secondary)
            } else {
                chart("Ресурсы, %",rows:rows,series:[("ЦП",\.cpu,Color.accentColor),("Память",\.memory,Color.teal),("Подкачка",\.swap,Color.orange)],percentAxis:true)
                chart("Сеть, байт/с",rows:rows,series:[("Отправка",\.netUp,Color.accentColor),("Приём",\.netDown,Color.gray)],percentAxis:false)
            }
            Text(showArchive ? "Архивы sysstat · обычно 10 мин между точками; RAM по формуле sysstat. Исторический диск и службы не сохраняются sysstat в этой интеграции.":"Опрос выбранного сервера каждые 30 с при открытом дашборде; до 240 замеров за сеанс.")
                .font(.caption2).foregroundStyle(.secondary)
            Text("Сумма сетевых интерфейсов без loopback; виртуальные интерфейсы могут учитывать один трафик дважды.").font(.caption2).foregroundStyle(.secondary)
        }.panelCard()
    }
    private func chart(_ title:String,rows:[LinuxPoint],series:[(String,KeyPath<LinuxPoint,Double?>,Color)],percentAxis:Bool)->some View {
        let values = series.flatMap { item in rows.compactMap { $0[keyPath:item.1] } }
        let ceiling:Double = percentAxis ? 100:max(1,(values.max() ?? 1)*1.1)
        return VStack(alignment:.leading,spacing:6) {
            Text(title).font(.subheadline.weight(.medium))
            if values.isEmpty {
                Text("Нет доступных показателей.").font(.caption).foregroundStyle(.secondary)
            } else {
                Chart {
                    ForEach(series.indices,id:\.self) {index in
                        let item=series[index]
                        ForEach(rows) {p in
                            if let value=p[keyPath:item.1] {
                                LineMark(x:.value("Время",p.date),y:.value("Значение",value),series:.value("Метрика",item.0))
                                    .foregroundStyle(item.2)
                                if rows.count==1 {PointMark(x:.value("Время",p.date),y:.value("Значение",value)).foregroundStyle(item.2)}
                            }
                        }
                    }
                }.chartYScale(domain:0...ceiling)
                    .frame(height:130)
                HStack {ForEach(series.indices,id:\.self){i in Label(series[i].0,systemImage:"circle.fill").foregroundStyle(series[i].2).font(.caption2)}}
            }
        }
    }
    private func export() async {
        guard store.selectedID==id,!paused else{return}
        exporting=true;defer{exporting=false}
        let requested=Date()
        await store.refreshLinux(profile)
        guard store.selectedID==id,!Task.isCancelled else{return}
        guard store.linuxErrors[id]==nil,let received=observation?.receivedAt,received>=requested else {
            exportMessage="Свежий замер недоступен. Отчёт не создан.";return
        }
        let report=LinuxDiagnosticReport(applicationVersion:AppVersion.display,createdAt:Date(),current:snapshot,
                                         recent:store.linuxRecent[id] ?? [],archive:store.linuxArchives[id])
        do {
            let e=JSONEncoder();e.outputFormatting=[.prettyPrinted,.sortedKeys];e.dateEncodingStrategy = .iso8601
            let data=try e.encode(report)
            let f=DateFormatter();f.dateFormat="yyyyMMdd-HHmmss"
            let panel=NSSavePanel();panel.allowedContentTypes=[.json];panel.nameFieldStringValue="3xuist-linux-report-"+f.string(from:Date())+".json"
            if panel.runModal() == .OK,let url=panel.url {
                try data.write(to:url,options:.atomic)
                try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
                exportMessage="Отчёт сохранён: "+url.lastPathComponent
            }
        } catch {exportMessage=error.localizedDescription}
    }
}


@MainActor struct LinuxSSHView:View {
    @EnvironmentObject var store:AppStore
    let profile:ServerProfile
    let edit:()->Void
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                VStack(alignment:.leading,spacing:10) {
                    Label("SSH-подключение",systemImage:"terminal").font(.headline)
                    if let config=store.sshConfiguration(profile) {
                        Text(config.destination).font(.body.monospaced())
                        Text(config.usesKeychain ? "Выбранный ключ · Keychain":"SSH-agent · стандартные ключи").font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button("Проверить SSH"){Task{await store.checkSSH(profile)}}.disabled(store.sshBusy.contains(profile.id))
                            if store.sshBusy.contains(profile.id) {ProgressView().controlSize(.small)}
                        }
                    } else {Text("SSH не настроен.").foregroundStyle(.secondary)}
                    Button("Настроить SSH…",action:edit).disabled(store.sshBusy.contains(profile.id) || store.linuxArchiveBusy.contains(profile.id))
                    Text("Для этого профиля нет команд изменения сервера. Диагностика, графики и JSON-отчёт доступны на дашборде.").font(.caption).foregroundStyle(.secondary)
                    Link("Инструкция по SSH",destination:URL(string:"https://github.com/goyongsu/3xuist/blob/main/Documentation/SSH.ru.md")!)
                }.panelCard()
                VStack(alignment:.leading,spacing:8) {
                    Label("Журнал SSH",systemImage:"list.bullet.rectangle").font(.headline)
                    if (store.sshLogs[profile.id] ?? []).isEmpty {Text("Проверок пока нет.").font(.caption).foregroundStyle(.secondary)}
                    ForEach(store.sshLogs[profile.id] ?? []) {row in
                        Text(row.time.formatted(date:.omitted,time:.standard)).font(.caption2).foregroundStyle(.secondary)
                        Text(row.message).font(.caption).textSelection(.enabled)
                        Divider()
                    }
                }.panelCard()
            }.padding(20)
        }
    }
}

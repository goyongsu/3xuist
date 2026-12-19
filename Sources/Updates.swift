import SwiftUI
import AppKit

enum AppVersion {
    static let current=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "0.1.3"
    // Numeric version first, then stable > rc > beta > alpha. Unknown tags
    // are not treated as an update, e.g. rolling dev builds.
    static func compare(_ a:String,_ b:String)->ComparisonResult? {
        func parse(_ raw:String)->(String,String)? {
            let v=raw.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
            let clean=v.hasPrefix("v") ? String(v.dropFirst()) : v
            let parts=clean.split(separator:"-",maxSplits:1)
            guard let base=parts.first,base.range(of:"^[0-9]+(\\.[0-9]+){1,3}$",options:.regularExpression) != nil else {return nil}
            return (String(base),parts.count>1 ? String(parts[1]) : "")
        }
        guard let x=parse(a),let y=parse(b) else {return nil}
        let base=x.0.compare(y.0,options:.numeric)
        if base != .orderedSame {return base}
        if x.1.isEmpty != y.1.isEmpty {return x.1.isEmpty ? .orderedDescending : .orderedAscending}
        func rank(_ s:String)->Int {s.hasPrefix("rc") ? 3 : (s.hasPrefix("beta") ? 2 : (s.hasPrefix("alpha") ? 1 : 0))}
        if rank(x.1) != rank(y.1) {return rank(x.1)>rank(y.1) ? .orderedDescending : .orderedAscending}
        return x.1.compare(y.1,options:.numeric)
    }
}
private struct GitHubRelease:Decodable {
    let tag_name:String
    let html_url:URL
    let draft:Bool
}
private struct InstallRequest {
    let profile:ServerProfile
    let version:String?
    var title:String {version == nil ? "Обновить панель 3x-ui?" : "Установить Xray "+(version ?? "")+"?"}
    var detail:String {
        "Сервер «"+profile.name+"». "+(version == nil ? "Панель использует свой текущий канал обновлений и перезапустится." : "Обновление движка может временно прервать подключения.")+" Рекомендуется предварительно сохранить резервную копию базы."
    }
}
@MainActor struct UpdatesView:View {
    @EnvironmentObject var store:AppStore
    @AppStorage("releaseRepository") private var repository="goyongsu/3xuist"
    @State private var appRelease:GitHubRelease?
    @State private var appChecking=false
    @State private var appMessage="Проверка ещё не выполнялась."
    @State private var appChecked:Date?
    @State private var panelChecking=false
    @State private var panelInfo:JSONValue = .null
    @State private var panelMessage="Проверьте доступность обновлений."
    @State private var panelChecked:Date?
    @State private var xrayVersions:[String]=[]
    @State private var xrayVersion=""
    @State private var xrayMessage="Проверьте доступные версии."
    @State private var xrayChecked:Date?
    @State private var xrayChecking=false
    @State private var pending:InstallRequest?
    @State private var clearTracking=false
    private var currentPanel:String {store.status["panelVersion"].text}
    private var currentXray:String {store.status["xray"]["version"].text}
    private var selectedOperationMessage:String? {store.selectedID.flatMap{store.operationMessages[$0]}}
    private var awaitingResult:Bool {store.selectedID.flatMap{store.panelUpdateRuns[$0]} != nil}
    private var canOperate:Bool {store.connected && !store.busy && !store.serverOperationActive && !awaitingResult}
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                Text("Обновления").font(.title2.weight(.semibold))
                VStack(alignment:.leading,spacing:10) {
                    HStack {
                        Label("3xuist",systemImage:"app.badge").font(.headline)
                        Spacer()
                        Button("Проверить"){Task{await checkApp()}}.disabled(appChecking || repository.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                    }
                    LabeledContent("Установлено",value:AppVersion.current+" alpha")
                    HStack {
                        TextField("Владелец/репозиторий GitHub",text:$repository).textFieldStyle(.roundedBorder)
                            .onChange(of:repository){_ in appRelease=nil;appMessage="Проверьте релизы.";appChecked=nil}
                        if repository.isEmpty {Button("Использовать goyongsu/3xuist"){repository="goyongsu/3xuist"}.buttonStyle(.borderless)}
                    }
                    if appChecking {ProgressView().controlSize(.small)}
                    Text(appMessage).font(.caption).foregroundStyle(.secondary)
                    if let release=appRelease {
                        HStack{
                            Text("Релиз "+release.tag_name).font(.callout)
                            Spacer()
                            Button("Открыть релиз"){NSWorkspace.shared.open(release.html_url)}
                        }
                    }
                    checkDate(appChecked)
                }.panelCard()
                if let p=store.selected,store.connected {
                    Text("Сервер · "+p.name).font(.headline).foregroundStyle(.secondary)
                    VStack(alignment:.leading,spacing:10) {
                        HStack{
                            Label("Xray-core",systemImage:"cpu").font(.headline);Spacer()
                            Button("Проверить"){Task{await checkXray()}}.disabled(xrayChecking || !canOperate)
                        }
                        LabeledContent("Установлено",value:currentXray.isEmpty ? "—":currentXray)
                        if !xrayVersions.isEmpty {
                            HStack {
                                Picker("Доступная версия",selection:$xrayVersion){ForEach(xrayVersions,id:\.self){Text($0).tag($0)}}
                                Button("Установить"){pending=InstallRequest(profile:p,version:xrayVersion)}
                                    .buttonStyle(.borderedProminent).disabled(!canOperate || xrayVersion.isEmpty || AppVersion.compare(xrayVersion,currentXray) == .orderedSame)
                            }
                        }
                        if xrayChecking {ProgressView().controlSize(.small)}
                        Text(xrayMessage).font(.caption).foregroundStyle(.secondary)
                        checkDate(xrayChecked)
                    }.panelCard()
                    VStack(alignment:.leading,spacing:10) {
                        HStack {
                            Label("Панель 3x-ui",systemImage:"server.rack").font(.headline);Spacer()
                            Button("Проверить"){Task{await checkPanel()}}.disabled(panelChecking || !canOperate)
                        }
                        LabeledContent("Установлено",value:currentPanel.isEmpty ? "—":currentPanel)
                        Text(panelMessage).font(.caption).foregroundStyle(.secondary)
                        if panelChecking {ProgressView().controlSize(.small)}
                        if panelInfo.notNull {
                            DisclosureGroup("Ответ панели") {
                                Text(panelInfo.pretty).font(.system(.caption,design:.monospaced)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                            }
                            Button("Запустить обновление"){pending=InstallRequest(profile:p,version:nil)}
                                .buttonStyle(.borderedProminent).disabled(!canOperate || explicitlyCurrent)
                        }
                        checkDate(panelChecked)
                        if awaitingResult {
                            HStack {
                                Button("Проверить результат установки"){Task{await store.checkPendingPanelUpdate()}}.disabled(store.serverOperationActive)
                                Button("Прекратить ожидание"){clearTracking=true}.disabled(store.serverOperationActive)
                            }
                        }
                    }.panelCard()
                    if store.serverOperationActive || selectedOperationMessage != nil {
                        HStack{
                            if store.serverOperationActive {ProgressView().controlSize(.small)}
                            Text(selectedOperationMessage ?? "Выполняется операция…").font(.callout).textSelection(.enabled)
                        }.panelCard()
                    }
                } else {
                    Text("Подключитесь к панели, чтобы проверить версии Xray и 3x-ui.").foregroundStyle(.secondary).panelCard()
                    if let message=selectedOperationMessage {Text(message).font(.caption).panelCard()}
                }
            }.padding(20)
        }
        .alert(pending?.title ?? "Обновление",isPresented:Binding(get:{pending != nil},set:{if !$0{pending=nil}})) {
            Button("Отмена",role:.cancel){pending=nil}
            Button("Установить",role:.destructive){
                guard let request=pending else {return}
                pending=nil
                Task {
                    await store.installUpdate(profile:request.profile,version:request.version)
                    if store.selectedID==request.profile.id {panelInfo = .null;xrayVersions=[];panelMessage="Проверьте версию повторно.";xrayMessage="Проверьте версию повторно."}
                }
            }
        } message:{Text(pending?.detail ?? "")}
        .confirmationDialog("Прекратить отслеживание результата?",isPresented:$clearTracking,titleVisibility:.visible) {
            Button("Прекратить ожидание",role:.destructive){
                if let id=store.selectedID,!store.serverOperationActive {
                    store.panelUpdateRuns.removeValue(forKey:id)
                    store.operationMessages[id]="Отслеживание прекращено. Это не отменяет обновление на сервере; проверьте состояние панели."
                }
            }
        } message:{Text("Операция на сервере не отменяется. Прежде чем запускать новое обновление, убедитесь, что предыдущее завершилось.")}
    }
    private var latestPanel:String {
        for key in ["latestVersion","latest","version","tag_name","tagName","remoteVersion"] {
            if !panelInfo[key].text.isEmpty {return panelInfo[key].text}
        }
        return panelInfo.text
    }
    private var explicitlyCurrent:Bool {
        for key in ["hasUpdate","updateAvailable","available","isUpdateAvailable","hasNewVersion"] {
            if case .bool(let v)=panelInfo[key] {return !v}
        }
        return !latestPanel.isEmpty && AppVersion.compare(latestPanel,currentPanel) == .orderedSame
    }
    @ViewBuilder private func checkDate(_ date:Date?)->some View {
        if let date=date {Text("Проверено: "+date.formatted(date:.abbreviated,time:.shortened)).font(.caption2).foregroundStyle(.secondary)}
    }
    private func checkApp() async {
        let slug=repository.trimmingCharacters(in:.whitespacesAndNewlines)
        guard slug.range(of:"^[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+$",options:.regularExpression) != nil,
              !slug.hasSuffix("/."),!slug.hasSuffix("/.."),
              let url=URL(string:"https://api.github.com/repos/"+slug+"/releases?per_page=30") else {
            appMessage="Укажите публичный репозиторий в формате owner/repo.";return
        }
        appChecking=true;appRelease=nil
        defer{appChecking=false}
        do {
            var req=URLRequest(url:url);req.timeoutInterval=15
            req.setValue("application/vnd.github+json",forHTTPHeaderField:"Accept")
            let(data,response)=try await URLSession.shared.data(for:req)
            guard slug==repository.trimmingCharacters(in:.whitespacesAndNewlines) else {return}
            guard let http=response as? HTTPURLResponse else {throw AppError.invalidResponse}
            if http.statusCode==404 {throw AppError.message("Репозиторий не найден или закрыт. Общедоступных релизов пока нет.")}
            guard http.statusCode==200 else {throw AppError.http(http.statusCode)}
            let releases=try JSONDecoder().decode([GitHubRelease].self,from:data)
            let current=AppVersion.current+"-alpha"
            let valid=releases.filter{!$0.draft && AppVersion.compare($0.tag_name,current) != nil && $0.html_url.scheme=="https" && $0.html_url.host=="github.com"}
            let latest=valid.max{AppVersion.compare($0.tag_name,$1.tag_name) == .orderedAscending}
            appChecked=Date()
            if let latest=latest,AppVersion.compare(latest.tag_name,current) == .orderedDescending {
                appRelease=latest;appMessage="Доступно обновление. Скачивание и установка — вручную со страницы релиза."
            } else {appMessage=latest == nil ? "Опубликованных версионных релизов нет." : "Новых версий нет."}
        }catch {if slug==repository.trimmingCharacters(in:.whitespacesAndNewlines){appMessage=error.localizedDescription;appChecked=Date()}}
    }
    private func checkXray() async {
        guard let api=store.api,let id=store.selectedID,canOperate else {return}
        xrayChecking=true;xrayVersions=[];xrayVersion=""
        defer{xrayChecking=false}
        do {
            let result=try await api.get(["panel","api","server","getXrayVersion"])
            guard store.selectedID==id,store.api===api else{return}
            guard case .array(let array)=result else {throw AppError.invalidResponse}
            xrayVersions=Array(Set(array.map(\.text).filter{AppVersion.compare($0,$0) != nil})).sorted{AppVersion.compare($0,$1) == .orderedDescending}
            xrayVersion=xrayVersions.first ?? "";xrayChecked=Date()
            xrayMessage=xrayVersions.isEmpty ? "Нет доступных версий." : (AppVersion.compare(xrayVersion,currentXray) == .orderedDescending ? "Доступна более новая версия." : "Выберите нужную версию движка.")
        }catch{if store.selectedID==id{xrayMessage=error.localizedDescription;xrayChecked=Date()}}
    }
    private func checkPanel() async {
        guard let api=store.api,let id=store.selectedID,canOperate else {return}
        panelChecking=true;panelInfo = .null
        defer{panelChecking=false}
        do {
            let info=try await api.get(["panel","api","server","getPanelUpdateInfo"])
            guard store.selectedID==id,store.api===api else{return}
            panelInfo=info;panelChecked=Date()
            panelMessage=explicitlyCurrent ? "По ответу панели обновление не требуется." : (!latestPanel.isEmpty ? "Версия в канале панели: "+latestPanel : "Ответ получен. Установка использует канал сервера.")
            if !info.notNull {panelMessage="Панель не вернула сведения об обновлении."}
        }catch{if store.selectedID==id{panelMessage=error.localizedDescription;panelChecked=Date()}}
    }
}
@MainActor extension AppStore {
    func installUpdate(profile:ServerProfile,version:String?) async {
        let id=profile.id
        guard let api=api,selected?.sameLogin(as:profile)==true, panelUpdateRuns[id]==nil,beginServerOperation(id) else {return}
        defer {endServerOperation(id)}
        operationMessages[id]="Запрос на установку…"
        do {
            if let version=version {
                _=try await api.call(["panel","api","server","installXray",version],method:"POST")
                let newStatus=try await api.status()
                let installed=newStatus["xray"]["version"].text
                operationMessages[id]=AppVersion.compare(installed,version) == .orderedSame ? "Xray обновлён: "+installed : "Панель приняла запрос. Версия после установки: "+(installed.isEmpty ? "не подтверждена":installed)
            } else {
                let response=try await api.call(["panel","api","server","updatePanel"],method:"POST")
                let run=response["runId"].text
                guard !run.isEmpty else {throw AppError.message("Запрос принят, но панель не вернула runId; результат нужно проверить вручную.")}
                panelUpdateRuns[id]=run
                operationMessages[id]="Панель перезапускается. Ожидаем подтверждения установки…"
                for _ in 0..<18 {
                    try await Task.sleep(nanoseconds:5_000_000_000)
                    if let result=try? await api.get(["panel","api","server","getUpdateStatus"]),
                       finishPanelRun(id:id,run:run,result:result) {break}
                }
                if panelUpdateRuns[id] != nil {operationMessages[id]="Результат ещё не подтверждён. После восстановления связи нажмите «Проверить результат установки»."}
            }
        } catch {operationMessages[id]="Установка не подтверждена: "+error.localizedDescription}
        if selectedID==id,connected {await refreshStatus()}
    }
    func checkPendingPanelUpdate() async {
        guard let id=selectedID,let run=panelUpdateRuns[id],let api=api,beginServerOperation(id) else{return}
        defer{endServerOperation(id)}
        do {
            let result=try await api.get(["panel","api","server","getUpdateStatus"])
            if !finishPanelRun(id:id,run:run,result:result) {operationMessages[id]="Установка ещё не подтверждена для этого запуска."}
            if selectedID==id,connected {await refreshStatus()}
        }catch{operationMessages[id]="Не удалось проверить результат: "+error.localizedDescription}
    }
    private func finishPanelRun(id:UUID,run:String,result:JSONValue)->Bool {
        guard result["runId"].text==run else {return false}
        switch result["state"].text {
        case "success":operationMessages[id]="Панель подтвердила успешное обновление."
        case "failed":operationMessages[id]="Панель сообщила об ошибке обновления, код "+String(result["exitCode"].int)+"."
        default:return false
        }
        panelUpdateRuns.removeValue(forKey:id)
        return true
    }
}

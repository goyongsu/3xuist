import SwiftUI
import CoreImage.CIFilterBuiltins
import AppKit

@MainActor struct ClientsView: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var vpn: VPNProfiles
    @State private var edit: ClientDraft?
    @State private var detail: ClientRow?
    @State private var action: ClientAction?
    @AppStorage("clientsShowInbounds") private var showInbounds=true
    @AppStorage("clientsShowExpiry") private var showExpiry=true
    @AppStorage("clientsShowLimits") private var showLimits=true
    var pageCount:Int {max(1,(store.filtered+store.pageSize-1)/store.pageSize)}
    var body: some View {
        VStack(spacing:12) {
            HStack(alignment:.center) {
                Text("Клиенты").font(.title2.weight(.semibold))
                Text("\(store.filtered)").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Menu {
                    Toggle("Подключения",isOn:$showInbounds)
                    Toggle("Срок действия",isOn:$showExpiry)
                    Toggle("Лимиты",isOn:$showLimits)
                    Divider()
                    Button("Сортировка по умолчанию"){store.resetClientSort()}
                } label:{Label("Колонки",systemImage:"tablecells")}
                Button {Task {await store.refreshInbounds();edit=ClientDraft()}} label:{Label("Новый клиент",systemImage:"plus")}
                    .buttonStyle(.borderedProminent).disabled(!store.connected || store.busy || store.serverOperationActive)
            }
            HStack {
                TextField("Поиск по имени, группе, комментарию",text:$store.search)
                    .textFieldStyle(.roundedBorder).onSubmit{reload()}
                Button {reload()} label:{Image(systemName:"magnifyingglass")}.help("Найти")
                Picker("Статус",selection:$store.filter) {
                    Text("Все").tag("");Text("В сети").tag("online");Text("Активные").tag("active");Text("Отключённые").tag("deactive");Text("Исчерпанные").tag("depleted");Text("Истекающие").tag("expiring")
                }.labelsHidden().frame(width:145).onChange(of:store.filter){reload()}
            }
            GeometryReader { proxy in
                let columns=ClientColumns(inbounds:showInbounds,expiry:showExpiry,limits:showLimits,available:max(0,proxy.size.width-14))
                ScrollView(.horizontal) {
                    VStack(spacing:6) {
                        header(columns).frame(maxWidth:.infinity,alignment:.leading)
                        Divider()
                        if store.clients.isEmpty {
                            Spacer()
                            Text(store.busy ? "Загрузка…" : "Нет клиентов").foregroundStyle(.secondary)
                            Spacer()
                        } else {
                            ScrollView(.vertical) {
                                LazyVStack(spacing:3) {
                                    ForEach(store.clients) {c in
                                        clientRow(c,columns:columns).frame(width:columns.total,alignment:.leading)
                                    }
                                }.frame(maxWidth:.infinity,alignment:.leading)
                            }
                        }
                    }.frame(width:columns.total+14,height:proxy.size.height,alignment:.top)
                }
            }
            Divider()
            HStack {
                Picker("На странице",selection:$store.pageSize) {
                    ForEach([15,25,50,100,150],id:\.self) {Text(String($0)).tag($0)}
                }.frame(width:160).onChange(of:store.pageSize){store.page=1;store.renderClientPage()}
                Spacer()
                Button {store.page=max(1,store.page-1);store.renderClientPage()} label:{Image(systemName:"chevron.left")}.disabled(store.page<=1 || store.busy)
                Text("\(store.page) / \(pageCount)").font(.caption.monospacedDigit())
                Button {store.page=min(pageCount,store.page+1);store.renderClientPage()} label:{Image(systemName:"chevron.right")}.disabled(store.page>=pageCount || store.busy)
            }
        }.padding(20)
        .onChange(of:showInbounds){if !showInbounds && store.clientSortKey == .inbounds {store.resetClientSort()}}
        .onChange(of:showExpiry){if !showExpiry && store.clientSortKey == .expiry {store.resetClientSort()}}
        .onChange(of:showLimits){if !showLimits && store.clientSortKey == .limits {store.resetClientSort()}}
        .sheet(item:$edit) { d in ClientEditor(draft:d) }
        .sheet(item:$detail) { c in ClientDetail(client:c) }
        .alert("Подтвердите действие",isPresented:Binding(get:{action != nil},set:{if !$0 {action=nil}})) {
            Button("Отмена",role:.cancel){action=nil}
            Button("Подтвердить",role:.destructive){if let a=action {action=nil;Task{await execute(a)}}}
        } message: {Text(action?.message ?? "")}
    }
    private func header(_ columns:ClientColumns)->some View {
        HStack(spacing:ClientColumns.gap) {
            sortHeader("В сети",key:.presence,width:columns.online,help:"Присутствие и последняя активность")
            sortHeader("Клиент",key:.name,width:columns.client,help:"Имя клиента")
            if showInbounds {sortHeader("Подключения",key:.inbounds,width:columns.inbound,help:"Название первого Inbound")}
            sortHeader("Трафик",key:.traffic,width:columns.traffic,leading:8,help:"Суммарный трафик")
            if showExpiry {sortHeader("Срок действия",key:.expiry,width:columns.expiry,help:"Дата истечения; бессрочные в конце при сортировке по возрастанию")}
            if showLimits {sortHeader("Лимиты",key:.limits,width:columns.limits,help:"Сначала IP, затем HWID; безлимит считается максимальным")}
            sortHeader("Статус доступа",key:.access,width:columns.access,help:"Активен, исчерпан, истёк, отключён")
            Color.clear.frame(width:columns.actions,height:1)
        }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
            .padding(.horizontal,ClientColumns.padding).padding(.vertical,4)
    }
    private func sortHeader(_ title:String,key:ClientSortKey,width:CGFloat,leading:CGFloat=0,help:String)->some View {
        let active=store.clientSortKey==key
        return Button {store.sortClients(by:key)} label:{
            HStack(spacing:3) {
                Text(title).lineLimit(1).minimumScaleFactor(0.8)
                if active {Image(systemName:store.clientSortDescending ? "arrow.down":"arrow.up").font(.caption2.weight(.semibold))}
            }.padding(.leading,leading).frame(width:width,alignment:.leading).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(active ? Color.primary:Color.secondary)
            .help("Сортировать: "+help+". Повторное нажатие меняет направление.")
    }
    private func clientRow(_ c:ClientRow,columns:ClientColumns)->some View {
        HStack(spacing:ClientColumns.gap) {
            presencePill(c).frame(width:columns.online,alignment:.leading)
            VStack(alignment:.leading,spacing:4) {
                Text(c.email).font(.body.weight(.medium)).lineLimit(1)
                if !c.comment.isEmpty {Text(c.comment).font(.caption).foregroundStyle(.secondary).lineLimit(1)}
                if !c.group.isEmpty {Label(c.group,systemImage:"folder").font(.caption2).foregroundStyle(.secondary).lineLimit(1)}
                if c.comment.isEmpty && c.group.isEmpty {Text("Без группы").font(.caption).foregroundStyle(.secondary)}
            }.frame(width:columns.client,alignment:.leading)
            if showInbounds {inboundsCell(c).frame(width:columns.inbound,alignment:.leading)}
            trafficCell(c).frame(width:columns.traffic,alignment:.leading)
            if showExpiry {expiryCell(c).frame(width:columns.expiry,alignment:.leading)}
            if showLimits {limitsCell(c).frame(width:columns.limits,alignment:.leading)}
            VStack(alignment:.leading,spacing:4) {
                StatusPill(label:c.enabled ? "Активен" : "Отключён",tint:c.enabled ? .blue : .orange)
                    .help(c.enabled ? "Клиент включён в настройках панели" : "Клиент отключён в настройках панели")
                if c.enabled,c.quotaExhausted {
                    Text("Лимит исчерпан").font(.caption2).foregroundStyle(.orange).lineLimit(1)
                }
                if c.enabled,c.expired {
                    Text("Срок истёк").font(.caption2).foregroundStyle(.orange)
                }
            }.frame(width:columns.access,alignment:.leading)
            Menu {
                Button("Информация и ссылки"){detail=c}
                Button("Редактировать"){edit=ClientDraft(client:c)}.disabled(!store.connected || store.serverOperationActive)
                Button(c.enabled ? "Отключить" : "Включить"){action=ClientAction(client:c,type:.toggle)}.disabled(!store.connected || store.serverOperationActive)
                Button("Сбросить трафик"){action=ClientAction(client:c,type:.reset)}.disabled(!store.connected || store.serverOperationActive)
                Divider()
                Button("Удалить",role:.destructive){action=ClientAction(client:c,type:.delete)}.disabled(!store.connected || store.serverOperationActive)
            } label:{Image(systemName:"ellipsis.circle")}.menuStyle(.borderlessButton).frame(width:columns.actions)
        }.padding(.horizontal,ClientColumns.padding).padding(.vertical,9)
            .frame(minHeight:50)
            .background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:7))
    }
    // Explicit intermediate values avoid a large tuple/Optional expression in
    // Swift's type checker (the Xcode 16.4 release build timed out here).
    private struct InboundDisplay {
        let name: String
        let info: String

        var tooltip: String {
            if info.isEmpty { return name }
            return name + " (" + info + ")"
        }
    }

    private func inboundDisplays(_ client: ClientRow) -> [InboundDisplay] {
        var items: [InboundDisplay] = []
        for id in client.inboundIDs {
            let fallback: String = "#\(id)"
            let row: InboundRow? = store.inbounds.first(where: { $0.id == id })
            if let row = row {
                let name: String = row.title.isEmpty ? fallback : row.title
                let info: String = "\(row.proto) · :\(row.port)"
                items.append(InboundDisplay(name: name, info: info))
            } else {
                items.append(InboundDisplay(name: fallback, info: ""))
            }
        }
        return items
    }

    private func inboundsCell(_ client: ClientRow) -> some View {
        let items: [InboundDisplay] = inboundDisplays(client)
        let title: String = items.first?.name ?? "—"
        let firstInfo: String = items.first?.info ?? ""
        var subtitle: String = firstInfo
        if items.count > 1 {
            let additional: Int = items.count - 1
            subtitle = "Ещё \(additional)"
            if !firstInfo.isEmpty {
                subtitle += " · " + firstInfo
            }
        }
        let tooltip: String
        if items.isEmpty {
            tooltip = "Нет привязанных Inbounds"
        } else {
            let lines: [String] = items.map { $0.tooltip }
            tooltip = lines.joined(separator: "\n")
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.medium))
                .lineLimit(1)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .help(tooltip)
    }

    private func trafficCell(_ c:ClientRow)->some View {
        let totalLabel: String = c.trafficTotal.map(clientBytes) ?? "—"
        let quotaLabel: String = c.limit > 0 ? clientBytes(c.limit) : "∞"
        let fill: Color = c.quotaExhausted ? .orange : .accentColor
        return VStack(alignment:.leading,spacing:4) {
            if let total=c.trafficTotal {
                HStack(alignment:.firstTextBaseline,spacing:4) {
                    Text(totalLabel)
                        .font(.system(size:16,weight:.semibold,design:.rounded))
                        .monospacedDigit().foregroundStyle(fill)
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Text("/ "+quotaLabel)
                        .font(.caption2).foregroundStyle(.secondary)
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                }
                HStack(spacing:8) {
                    trafficDirection(c.trafficUp,icon:"arrow.up",color:.blue,help:"Отправлено")
                    trafficDirection(c.trafficDown,icon:"arrow.down",color:.teal,help:"Получено")
                }
                if c.limit>0 {
                    ProgressView(value:min(1,max(0,total/c.limit)))
                        .controlSize(.small).tint(fill)
                        .help("Использовано "+String(format:"%.0f%%",total/c.limit*100))
                }
            } else {
                Text("Нет данных").font(.caption).foregroundStyle(.secondary)
                if c.limit>0 {Text("Лимит "+quotaLabel).font(.caption2).foregroundStyle(.secondary)}
            }
        }
        .padding(.vertical,5).padding(.horizontal,8)
        .frame(maxWidth:.infinity,alignment:.leading)
        .background(fill.opacity(0.075),in:RoundedRectangle(cornerRadius:7))
        .help(c.trafficTotal == nil ? "Панель не вернула счётчики трафика" : "Всего: "+totalLabel+" · Лимит: "+quotaLabel)
    }
    private func trafficDirection(_ value:Double?,icon:String,color:Color,help:String)->some View {
        HStack(spacing:3) {
            Image(systemName:icon).foregroundStyle(color)
            Text(value.map(clientBytes) ?? "—").foregroundStyle(.primary)
        }
        .font(.caption2).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        .help(help+": "+(value.map(clientBytes) ?? "—"))
    }
    private func expiryCell(_ c:ClientRow)->some View {
        VStack(alignment:.leading,spacing:4) {
            if let date=c.expiryDate {
                Text(date.formatted(.dateTime.day().month(.abbreviated).year().locale(Locale(identifier:"ru_RU"))))
                    .font(.caption.weight(.medium)).lineLimit(1).foregroundStyle(c.expired ? Color.orange:.primary)
                Text(c.expired ? "Истёк":timeRemaining(date)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                // The exact time remains available even on narrow windows.
            } else if c.expiry < 0 {
                Text("Отложенный").font(.caption.weight(.medium))
                Text("Срок при активации").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            } else {
                Text(c.raw["expiryTime"].notNull ? "Бессрочно":"—").font(.caption).foregroundStyle(.secondary)
            }
        }.help(c.expiryDate.map{$0.formatted(date:.long,time:.shortened)} ?? "Срок действия клиента")
    }
    private func limitsCell(_ c:ClientRow)->some View {
        VStack(alignment:.leading,spacing:4) {
            Text("IP: "+limitLabel(c.raw["limitIp"])).font(.caption).monospacedDigit().lineLimit(1)
            Text("HWID: "+limitLabel(c.raw["limitHwid"])).font(.caption2).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        }.help("Настроенные лимиты IP и идентификаторов устройств; не число активных подключений")
    }
    private func limitLabel(_ v:JSONValue)->String {
        guard let n=v.optionalNumber,n>=0 else{return "—"}
        return n==0 ? "∞":String(v.int)
    }
    private func clientBytes(_ n:Double)->String {n==0 ? "0 Б":bytes(n)}
    private func timeRemaining(_ date:Date)->String {
        let d=max(0,date.timeIntervalSinceNow)
        if d>=86400 {return "Осталось "+String(Int(d/86400))+" д."}
        if d>=3600 {return "Осталось "+String(Int(d/3600))+" ч."}
        return "Менее часа"
    }
    private func lastSeenLabel(_ ts:Double)->String {
        let seconds=max(0,Date().timeIntervalSince1970-ts)
        if seconds<5 {return "Только что"}
        if seconds<60 {return String(Int(seconds))+" с. назад"}
        if seconds<3600 {return String(Int(seconds/60))+" мин. назад"}
        if seconds<86400 {return String(Int(seconds/3600))+" ч. "+String(Int(seconds.truncatingRemainder(dividingBy:3600)/60))+" мин."}
        return String(Int(seconds/86400))+" д. "+String(Int(seconds.truncatingRemainder(dividingBy:86400)/3600))+" ч."
    }
    @ViewBuilder func presencePill(_ c:ClientRow)->some View {
        VStack(alignment:.leading,spacing:3) {
            switch store.presence(for:c.email) {
            case .online:StatusPill(label:"В сети",tint:.green)
            case .offline:StatusPill(label:"Не в сети",tint:.secondary)
            case .unknown:StatusPill(label:"Нет данных",tint:.secondary).help("Актуальный онлайн-статус недоступен")
            }
            let seen=store.lastActivity(for:c)
            if seen.isFinite,seen>0 {
                Text(lastSeenLabel(seen))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    .help("Последняя активность: "+Date(timeIntervalSince1970:seen).formatted(date:.abbreviated,time:.standard))
            } else {
                Text("Нет отметки").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
    func reload(){store.page=1;Task{await store.refreshClients()}}
    func execute(_ a:ClientAction) async {
        let path=["panel","api","clients"]
        switch a.type {
        case .toggle: _=await store.mutate(path+["update",a.client.email],body:.object(["enable":.bool(!a.client.enabled)]))
        case .reset: _=await store.mutate(path+["resetTraffic",a.client.email])
        case .delete: _=await store.mutate(path+["del",a.client.email])
        }
    }
}
// A single geometry source for labels AND cells. Only the name column flexes.
private struct ClientColumns {
    static let gap:CGFloat=10
    static let padding:CGFloat=12
    let online:CGFloat=108
    let inbound:CGFloat=145
    let traffic:CGFloat=210
    let expiry:CGFloat=120
    let limits:CGFloat=83
    let access:CGFloat=118
    let actions:CGFloat=34
    let client:CGFloat
    let total:CGFloat
    init(inbounds:Bool,expiry:Bool,limits:Bool,available:CGFloat) {
        let base:CGFloat=108+210+118+34+2*Self.padding
        let optional:CGFloat=(inbounds ? 145:0)+(expiry ? 120:0)+(limits ? 83:0)
        let count=5+(inbounds ? 1:0)+(expiry ? 1:0)+(limits ? 1:0)
        let fixed=base+optional+CGFloat(count-1)*Self.gap
        total=max(available,fixed+160)
        client=total-fixed
    }
}
struct ClientAction {
    enum Kind {case toggle,reset,delete}
    let client:ClientRow;let type:Kind
    var message:String {switch type {
    case .toggle:return "Изменить доступ клиента «\(client.email)» на выбранном сервере?"
    case .reset:return "Обнулить счётчики трафика клиента «\(client.email)»? Это действие может изменить состояние доступа."
    case .delete:return "Удалить клиента «\(client.email)» со всех связанных Inbounds? Действие необратимо."
    }}
}
struct ClientDraft: Identifiable {
    var id=UUID();var original:String?;var originalLimit:Double?;var originalExpiry:Double?;var email="";var group="";var comment="";var enabled=true;var quota="0";var expiry=false;var expiryDate=Date().addingTimeInterval(30*86400);var inboundIDs=Set<Int>()
    init(){}
    init(client:ClientRow){
        original=client.email;email=client.email;group=client.group;comment=client.comment;enabled=client.enabled
        originalLimit=client.limit;originalExpiry=client.expiry;quota=String(format:"%.3f",client.limit/1073741824); expiry=client.expiry>0
        if expiry {expiryDate=Date(timeIntervalSince1970:client.expiry/1000)}
        inboundIDs=Set(client.inboundIDs)
    }
}
@MainActor struct ClientEditor: View {
    @EnvironmentObject var store:AppStore
    @Environment(\.dismiss) var dismiss
    @State var draft:ClientDraft
    @State private var saving=false
    @State private var error:String?
    var body:some View {
        VStack(alignment:.leading,spacing:15) {
            Text(draft.original == nil ? "Новый клиент":"Редактирование клиента").font(.title2.weight(.semibold))
            Form {
                TextField("Имя / email",text:$draft.email)
                TextField("Группа",text:$draft.group)
                TextField("Комментарий",text:$draft.comment)
                TextField("Лимит, GiB (0 = безлимит)",text:$draft.quota)
                Toggle("Включён",isOn:$draft.enabled)
                Toggle("Срок действия",isOn:$draft.expiry)
                if draft.expiry {DatePicker("До",selection:$draft.expiryDate,displayedComponents:[.date,.hourAndMinute])}
                if draft.original == nil {
                    ForEach(store.inbounds) { inbound in
                        Toggle("\(inbound.title) · \(inbound.proto) :\(inbound.port)",isOn:Binding(get:{draft.inboundIDs.contains(inbound.id)},set:{enabled in if enabled {draft.inboundIDs.insert(inbound.id)} else {draft.inboundIDs.remove(inbound.id)}}))
                    }
                }
            }.formStyle(.grouped)
            if let error=error {Text(error).font(.caption).foregroundStyle(.red)}
            HStack {
                Spacer();Button("Отмена"){dismiss()}
                Button(saving ? "Сохранение…":"Сохранить") {Task{await save()}}.buttonStyle(.borderedProminent)
                    .disabled(saving || draft.email.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || (draft.original == nil && draft.inboundIDs.isEmpty))
            }
        }.padding(20).frame(width:490)
    }
    func save() async {
        guard let q=Double(draft.quota.replacingOccurrences(of:",",with:".")), q>=0,q.isFinite,q*1073741824<Double(Int64.max) else {error="Введите корректный лимит.";return}
        saving=true;defer{saving=false}
        let quotaBytes = draft.originalLimit.flatMap { draft.quota == String(format:"%.3f",$0/1073741824) ? $0 : nil } ?? q*1073741824
        let expiryMillis = draft.expiry ? draft.expiryDate.timeIntervalSince1970*1000 : 0
        let client:JSONValue = .object(["email":.string(draft.email),"group":.string(draft.group),"comment":.string(draft.comment),"enable":.bool(draft.enabled),"totalGB":.integer(Int64(quotaBytes.rounded())),"expiryTime":.integer(draft.expiry ? Int64(expiryMillis.rounded()):0)])
        let path=["panel","api","clients"]
        let result:Bool
        if let original=draft.original {result=await store.mutate(path+["update",original],body:client)}
        else {result=await store.mutate(path+["add"],body:.object(["client":client,"inboundIds":.array(draft.inboundIDs.sorted().map{.integer(Int64($0))})]))}
        if result {dismiss()} else {error=store.error ?? "Не удалось сохранить"}
    }
}
@MainActor struct ClientDetail: View {
    @EnvironmentObject var store:AppStore
    @EnvironmentObject var vpn:VPNProfiles
    @Environment(\.dismiss) var dismiss
    var client:ClientRow
    @State private var links:[String]=[]
    @State private var selected:String?
    @State private var loading=true
    var body:some View {
        VStack(alignment:.leading,spacing:13) {
            Text(client.email).font(.title2.weight(.semibold))
            Text("Ссылки на подключение").font(.headline)
            if loading {ProgressView()}
            else if links.isEmpty {Text("Ссылки отсутствуют или недоступны.").foregroundStyle(.secondary)}
            else {
                List(links.indices,id:\.self) { i in
                    HStack {Text(links[i].components(separatedBy:"://").first?.uppercased() ?? "LINK");Spacer()
                        Button("QR"){selected=links[i]}
                        Button("Копировать"){NSPasteboard.general.clearContents();NSPasteboard.general.setString(links[i],forType:.string)}
                        Button("В VPN"){do {try vpn.add(name:client.email,link:links[i]);store.notice="Профиль сохранён в VPN."}catch{store.error=error.localizedDescription}}
                    }
                }.frame(height:150)
                if let s=selected,let img=qr(s){Image(nsImage:img).interpolation(.none).resizable().scaledToFit().frame(width:165,height:165).frame(maxWidth:.infinity)}
            }
            HStack{Spacer();Button("Закрыть"){dismiss()}.keyboardShortcut(.defaultAction)}
        }.padding(20).frame(width:540)
            .task {links=await store.getLinks(email:client.email);loading=false}
    }
    func qr(_ value:String)->NSImage? {
        let f=CIFilter.qrCodeGenerator();f.message=Data(value.utf8)
        guard let output=f.outputImage,let cg=CIContext().createCGImage(output,from:output.extent) else{return nil}
        return NSImage(cgImage:cg,size:NSSize(width:output.extent.width,height:output.extent.height))
    }
}
@MainActor struct InboundsView: View {
    @EnvironmentObject var store:AppStore
    @State var confirm:InboundRow?
    var body:some View {
        ScrollView{
            VStack(alignment:.leading,spacing:12) {
                Text("Inbounds").font(.title2.weight(.semibold))
                ForEach(store.inbounds){i in HStack(spacing:13) {
                    Image(systemName:"arrow.left.arrow.right.circle").font(.title2).foregroundStyle(.secondary)
                    VStack(alignment:.leading,spacing:4){Text(i.title).font(.headline);Text(i.proto+" · :"+String(i.port)).font(.caption).foregroundStyle(.secondary)}
                    Spacer();Text(bytes(i.used)).monospacedDigit().font(.callout)
                    StatusPill(label:i.enabled ? "Активен":"Выключен",green:i.enabled)
                    Button(i.enabled ? "Отключить":"Включить"){confirm=i}.disabled(!store.connected || store.busy || store.serverOperationActive)
                }.panelCard()}
                if store.inbounds.isEmpty{Text("Нет подключений").foregroundStyle(.secondary)}
            }.padding(20)
        }.alert("Изменить состояние Inbound?",isPresented:Binding(get:{confirm != nil},set:{if !$0{confirm=nil}})) {
            Button("Отмена",role:.cancel){confirm=nil}
            Button("Подтвердить"){if let i=confirm{confirm=nil;Task{_=await store.mutate(["panel","api","inbounds","setEnable",String(i.id)],body:.object(["enable":.bool(!i.enabled)]))}}}
        } message:{Text("Изменение может повлиять на подключённых клиентов.")}
    }
}
@MainActor struct DataListView: View {
    @EnvironmentObject var store:AppStore
    var title:String;var kind:Section
    var data:[JSONValue] {kind == .nodes ? store.nodes:store.groups}
    var body:some View {
        ScrollView {VStack(alignment:.leading,spacing:12) {
            Text(title).font(.title2.weight(.semibold))
            ForEach(data.indices,id:\.self){i in
                let row=data[i]
                HStack{
                    Image(systemName:kind == .nodes ? "server.rack":"folder").foregroundStyle(.secondary).font(.title2)
                    VStack(alignment:.leading,spacing:3){Text(row["name"].text).font(.headline);if kind == .nodes{Text(row["address"].text).font(.caption).foregroundStyle(.secondary)}}
                    Spacer()
                    if kind == .nodes{StatusPill(label:row["status"].text,green:row["status"].text=="online");Text("\(row["latencyMs"].int) ms").font(.caption)}
                    Text("\(row["clientCount"].int) клиентов").foregroundStyle(.secondary)
                }.panelCard()
            }
            if data.isEmpty{Text("Нет записей").foregroundStyle(.secondary)}
        }.padding(20)}
    }
}
@MainActor struct LogsView: View {
    @EnvironmentObject var store:AppStore
    @State private var filter=""
    var body:some View {
        VStack(alignment:.leading,spacing:12){
            HStack{Text("Логи панели").font(.title2.weight(.semibold));Spacer();TextField("Фильтр",text:$filter).frame(width:180)}
            ScrollView {
                Text(store.logs.filter{filter.isEmpty || $0.localizedCaseInsensitiveContains(filter)}.joined(separator:"\n"))
                    .font(.system(.caption,design:.monospaced)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(10)
            }.background(Color(nsColor:.textBackgroundColor),in:RoundedRectangle(cornerRadius:8))
        }.padding(20)
    }
}
@MainActor struct XrayView: View {
    @EnvironmentObject var store:AppStore
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            XrayControls().panelCard()
            if !store.status["xray"]["errorMsg"].text.isEmpty {
                Text(store.status["xray"]["errorMsg"].text).foregroundStyle(.orange).panelCard()
            }
            Spacer()
        }.padding(20)
    }
}
private struct XrayCommand {
    var serverID: UUID
    var serverName: String
    var stop: Bool
    var route: String {stop ? "stopXrayService" : "restartXrayService"}
    var title: String {stop ? "Остановить Xray?" : "Перезапустить Xray?"}
    var message: String {
        stop ? "На сервере «"+serverName+"» остановятся все VPN/прокси-подключения Xray." :
        "На сервере «"+serverName+"» возможен краткий разрыв подключений клиентов Xray."
    }
}
// Shared service controls on Dashboard and the dedicated Xray page.
@MainActor struct XrayControls: View {
    @EnvironmentObject var store:AppStore
    let compact:Bool
    init(compact:Bool=false) {self.compact=compact}
    @State private var pending:XrayCommand?
    var state:String {store.status["xray"]["state"].text}
    var running:Bool {state.lowercased()=="running"}
    var stopped:Bool {["stop","stopped"].contains(state.lowercased())}
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(alignment:.center,spacing:compact ? 7:12) {
                Image(systemName:"cpu").font(.title2).foregroundStyle(.secondary)
                VStack(alignment:.leading,spacing:5) {
                    HStack(spacing:8) {
                        Text("Xray-core").font(.headline)
                        StatusPill(label:state.isEmpty ? "Нет данных" : (running ? "Работает" : (stopped ? "Остановлен" : state)),tint:running ? .green : .secondary)
                    }
                    Text("Версия: "+(store.status["xray"]["version"].text.isEmpty ? "—" : store.status["xray"]["version"].text))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button {prepare(stop:false)} label:{Label("Перезапустить",systemImage:"arrow.clockwise")}
                    .disabled(!store.connected || store.busy || store.serverOperationActive)
                    .help("Перезапустить движок Xray на выбранной панели")
                Button(role:.destructive){prepare(stop:true)} label:{Label("Остановить",systemImage:"stop.circle")}
                    .disabled(!store.connected || store.busy || store.serverOperationActive || stopped)
                    .help("Остановить движок Xray на выбранной панели")
            }
        }.controlSize(compact ? .small:.regular)
        .alert(pending?.title ?? "Управление Xray",isPresented:Binding(get:{pending != nil},set:{if !$0 {pending=nil}})){
            Button("Отмена",role:.cancel){pending=nil}
            Button("Подтвердить",role:.destructive) {
                guard let command=pending else {return}
                pending=nil
                Task {
                    // Confirmations are bound to the server selected when opened.
                    guard store.selectedID==command.serverID,store.connected else {return}
                    _=await store.mutate(["panel","api","server",command.route])
                }
            }
        }message:{Text(pending?.message ?? "")}
    }
    private func prepare(stop:Bool){
        guard let p=store.selected,store.connected else {return}
        pending=XrayCommand(serverID:p.id,serverName:p.name,stop:stop)
    }
}

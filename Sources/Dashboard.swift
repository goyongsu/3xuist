import SwiftUI
import Charts

@MainActor struct DashboardView: View {
    @EnvironmentObject var store: AppStore
    @State private var revealIP = true
    private var s: JSONValue { store.status }

    var body: some View {
        GeometryReader { proxy in
            let compact=proxy.size.height<690 || proxy.size.width<760
            let outer:CGFloat=compact ? 11:20
            let gap:CGFloat=compact ? 8:12
            let width=max(0,proxy.size.width-2*outer)
            // Measure the fixed rows at their real available width. Only the two
            // chart rows receive surplus height; normal windows need no scroll.
            ScrollView {
                DashboardStack(targetHeight:max(0,proxy.size.height-2*outer),compact:compact,gap:gap) {
                    dashboardHeader(compact:compact)
                        .fixedSize(horizontal:false,vertical:true)
                    XrayControls(compact:compact).panelCard(padding:compact ? 8:13)
                        .fixedSize(horizontal:false,vertical:true)
                    resourceRow(compact:compact,gap:gap)
                    HStack(alignment:.top,spacing:gap) {
                        trafficCard(compact:compact).frame(width:max(0,(width-gap)*0.63))
                        connectionsCard(compact:compact).frame(maxWidth:.infinity)
                    }.frame(maxHeight:.infinity)
                    utilityStrip(compact:compact).fixedSize(horizontal:false,vertical:true)
                    HStack(spacing:gap) {
                        CompactValue(title:"Клиенты",value:count(store.summary["total"]),icon:"person.2",compact:compact)
                        CompactValue(title:"Активные",value:count(store.summary["active"]),icon:"checkmark.circle",compact:compact)
                        CompactValue(title:"В сети",value:count(store.summary["onlineCount"]),icon:"person.crop.circle.badge.checkmark",compact:compact)
                    }.fixedSize(horizontal:false,vertical:true)
                }
                .frame(width:width)
                .padding(outer)
            }.scrollIndicators(.automatic)
        }
    }

    private func dashboardHeader(compact:Bool)->some View {
        HStack(alignment:.center,spacing:8) {
            VStack(alignment:.leading,spacing:compact ? 2:4) {
                Text(store.selected?.name ?? "Обзор сервера")
                    .font(.system(size:compact ? 21:27,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                Text("3x-ui "+(s["panelVersion"].text.isEmpty ? "—":s["panelVersion"].text))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength:5)
            if store.historyLoading {ProgressView().controlSize(.small)}
            if store.historyUnavailable {
                Image(systemName:"info.circle").foregroundStyle(.secondary)
                    .help("История панели недоступна или пока пуста. При наличии показаны локальные измерения.")
                    .accessibilityLabel("История панели недоступна, используются локальные измерения при наличии")
            }
            StatusPill(label:"Подключено",green:true)
            Picker("Период",selection:Binding(get:{store.historyRange},set:{store.changeHistoryRange($0)})) {
                ForEach(DashboardRange.allCases){Text($0.label).tag($0)}
            }.labelsHidden().frame(width:compact ? 88:105).help("Период истории всех графиков")
        }
    }
    private func resourceRow(compact:Bool,gap:CGFloat)->some View {
        HStack(alignment:.top,spacing:gap) {
            ResourceCard(title:"ЦП",icon:"cpu",value:DashboardMetric.cpu.snapshot(s),detail:cpuDetails,
                         samples:store.points(.cpu),range:store.historyRange,compact:compact)
            ResourceCard(title:"Память",icon:"memorychip",value:ratio(s["mem"]),detail:usage(s["mem"]),
                         samples:store.points(.mem),range:store.historyRange,compact:compact)
            ResourceCard(title:"Подкачка",icon:"arrow.left.arrow.right",value:ratio(s["swap"]),detail:usage(s["swap"]),
                         samples:store.points(.swap),range:store.historyRange,compact:compact,action:{store.section = .ssh})
            ResourceCard(title:"Диск",icon:"internaldrive",value:ratio(s["disk"]),detail:usage(s["disk"]),
                         samples:store.points(.diskUsage),range:store.historyRange,compact:compact)
        }.frame(maxHeight:.infinity)
    }
    private func utilityStrip(compact:Bool)->some View {
        HStack(alignment:.top,spacing:compact ? 8:15) {
            systemInfo(compact:compact).frame(maxWidth:.infinity,alignment:.leading)
            Divider()
            panelInfo(compact:compact).frame(maxWidth:.infinity,alignment:.leading)
            Divider()
            ipInfo(compact:compact).frame(maxWidth:.infinity,alignment:.leading)
        }.fixedSize(horizontal:false,vertical:true).panelCard(padding:compact ? 8:13)
    }
    private func trafficCard(compact:Bool)->some View {
        let up=store.points(.netUp),down=store.points(.netDown)
        return VStack(alignment:.leading,spacing:compact ? 5:10) {
            HStack {
                Label("Сетевой трафик",systemImage:"arrow.up.arrow.down").font(.headline)
                Spacer()
                Text(store.historyRange.label).font(.caption).foregroundStyle(.secondary)
            }
            HStack(alignment:.center,spacing:12) {
                seriesLabel("Отправка",value:rate(DashboardMetric.netUp.snapshot(s)),tint:.accentColor,symbol:"arrow.up")
                seriesLabel("Приём",value:rate(DashboardMetric.netDown.snapshot(s)),tint:.secondary,symbol:"arrow.down")
            }
            HistoryLines(first:up,second:down,range:store.historyRange,firstName:"Отправка",secondName:"Приём",throughput:true)
                .frame(minHeight:compact ? 36:65,maxHeight:.infinity)
            Divider()
            HStack(alignment:.top,spacing:11) {
                VStack(alignment:.leading,spacing:4){Text("Отправлено").font(.caption).foregroundStyle(.secondary);Text(byteValue(s["netTraffic"]["sent"])).font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)}
                    .frame(maxWidth:.infinity,alignment:.leading)
                Divider()
                VStack(alignment:.leading,spacing:4){Text("Получено").font(.caption).foregroundStyle(.secondary);Text(byteValue(s["netTraffic"]["recv"])).font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)}
                    .frame(maxWidth:.infinity,alignment:.leading)
                Divider()
                VStack(alignment:.leading,spacing:4){
                    Text("Среднее по истории").font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                    Text("↑ "+rate(mean(up))).font(.caption.weight(.semibold)).monospacedDigit().lineLimit(1)
                    Text("↓ "+rate(mean(down))).font(.caption.weight(.semibold)).monospacedDigit().lineLimit(1)
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.fixedSize(horizontal:false,vertical:true)
        }.frame(maxHeight:.infinity,alignment:.topLeading).panelCard(padding:compact ? 8:13)
    }
    private func connectionsCard(compact:Bool)->some View {
        let tcp=DashboardMetric.tcpCount.snapshot(s),udp=DashboardMetric.udpCount.snapshot(s)
        let total=tcp.flatMap { t in udp.map {t+$0} }
        return VStack(alignment:.leading,spacing:compact ? 5:10) {
            HStack {Label("Соединения",systemImage:"network").font(.headline);Spacer()}
            HStack(alignment:.firstTextBaseline,spacing:5){
                Text(total.map{String(format:"%.0f",$0)} ?? "—").font(.system(size:compact ? 23:29,weight:.semibold)).monospacedDigit()
                Text("сокетов").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing:12) {
                seriesLabel("TCP",value:count(s["tcpCount"]),tint:.accentColor,symbol:"circle.fill")
                seriesLabel("UDP",value:count(s["udpCount"]),tint:.secondary,symbol:"circle.fill")
            }
            HistoryLines(first:store.points(.tcpCount),second:store.points(.udpCount),range:store.historyRange,firstName:"TCP",secondName:"UDP",throughput:false)
                .frame(minHeight:compact ? 36:65,maxHeight:.infinity)
            Divider()
            HStack{Text("Период").font(.caption).foregroundStyle(.secondary);Spacer();Text(store.historyRange.label).font(.caption.weight(.medium))}
        }.frame(maxHeight:.infinity,alignment:.topLeading).panelCard(padding:compact ? 8:13)
    }
    private func systemInfo(compact:Bool)->some View {
        VStack(alignment:.leading,spacing:compact ? 4:8) {
            Label("Время работы",systemImage:"clock").font(.subheadline.weight(.semibold))
            HStack(alignment:.top,spacing:12) {
                smallValue("OS",value:uptime(s["uptime"].int))
                smallValue("Xray",value:xrayUptime)
            }
        }
    }
    private func panelInfo(compact:Bool)->some View {
        VStack(alignment:.leading,spacing:compact ? 4:8) {
            Label("Панель",systemImage:"server.rack").font(.subheadline.weight(.semibold))
            HStack(alignment:.top,spacing:12) {
                smallValue("Память",value:byteValue(s["appStats"]["mem"]))
                smallValue("Потоки",value:count(s["appStats"]["threads"]))
            }
            Text("Время работы: "+uptime(s["appStats"]["uptime"].int)).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
            if let date=store.lastUpdated{Text("Обновлено: "+date.formatted(date:.omitted,time:.standard)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)}
        }
    }
    private func ipInfo(compact:Bool)->some View {
        VStack(alignment:.leading,spacing:compact ? 4:8) {
            HStack {
                Label("IP-адреса сервера",systemImage:"globe").font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                Spacer()
                Button{revealIP.toggle()}label:{Image(systemName:revealIP ? "eye":"eye.slash")}.buttonStyle(.borderless).help(revealIP ? "Скрыть IP-адреса":"Показать IP-адреса")
            }
            if revealIP {
                Text(s["publicIP"]["ipv4"].text.isEmpty ? "IPv4 —" : s["publicIP"]["ipv4"].text)
                    .font(.system(.caption,design:.monospaced).weight(.medium)).textSelection(.enabled).lineLimit(1).minimumScaleFactor(0.7)
                Text(s["publicIP"]["ipv6"].text.isEmpty ? "IPv6 —" : s["publicIP"]["ipv6"].text)
                    .font(.system(.caption,design:.monospaced)).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1).minimumScaleFactor(0.6).help(s["publicIP"]["ipv6"].text)
            } else {Text("Скрыто").font(.caption).foregroundStyle(.secondary)}
        }
    }
    private func smallValue(_ title:String,value:String)->some View {
        VStack(alignment:.leading,spacing:4){Text(title).font(.caption).foregroundStyle(.secondary);Text(value).font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)}
            .frame(maxWidth:.infinity,alignment:.leading)
    }
    private func seriesLabel(_ title:String,value:String,tint:Color,symbol:String)->some View {
        HStack(spacing:5){Image(systemName:symbol).font(.caption).foregroundStyle(tint);Text(title).font(.caption).foregroundStyle(.secondary);Text(value).font(.caption.weight(.semibold)).monospacedDigit()}
            .lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth:.infinity,alignment:.leading)
    }
    private var cpuDetails:String {
        let cores=s["cpuCores"].int,threads=s["logicalPro"].int, mhz=s["cpuSpeedMhz"].number
        let frequency=mhz>0 ? " · "+String(format:"%.2f",mhz/1000)+" ГГц":""
        return (cores>0 ? "\(cores) ядер":"—")+(threads>0 ? " / \(threads) потоков":"")+frequency
    }
    private var xrayUptime:String {
        if s["xray"]["uptime"].notNull {return uptime(s["xray"]["uptime"].int)}
        let state=s["xray"]["state"].text.lowercased()
        if state=="running" {return "Работает"}
        if state=="stop" || state=="stopped" {return "Остановлен"}
        return state.isEmpty ? "—":state
    }
    private func usage(_ v:JSONValue)->String {
        guard let used=v["current"].optionalNumber ?? v["used"].optionalNumber,let total=v["total"].optionalNumber else{return "Нет данных"}
        return bytes(used)+" / "+bytes(total)
    }
    private func count(_ v:JSONValue)->String {v.notNull ? String(v.int):"—"}
    private func byteValue(_ v:JSONValue)->String {v.optionalNumber.map{bytes($0)} ?? "—"}
    private func uptime(_ n:Int)->String {
        n>0 ? (n>=86400 ? "\(n/86400) д. \((n%86400)/3600) ч.":"\(n/3600) ч. \((n%3600)/60) мин."):"—"
    }
}

// Six rows: header, Xray, resources, network, system information, counts.
// Minima preserve labels/axes at small sizes, and extra height belongs to charts.
private struct DashboardStack:Layout {
    let targetHeight:CGFloat
    let compact:Bool
    let gap:CGFloat
    func sizeThatFits(proposal:ProposedViewSize,subviews:Subviews,cache:inout ())->CGSize {
        let width=proposal.width ?? 800
        let heights=heightsFor(width:width,subviews:subviews)
        return CGSize(width:width,height:heights.reduce(0,+)+gap*CGFloat(max(0,heights.count-1)))
    }
    func placeSubviews(in bounds:CGRect,proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) {
        let heights=heightsFor(width:bounds.width,subviews:subviews)
        var y=bounds.minY
        for (index,subview) in subviews.enumerated() {
            subview.place(at:CGPoint(x:bounds.minX,y:y),anchor:.topLeading,
                          proposal:ProposedViewSize(width:bounds.width,height:heights[index]))
            y+=heights[index]+gap
        }
    }
    private func heightsFor(width:CGFloat,subviews:Subviews)->[CGFloat] {
        var heights=subviews.enumerated().map { index,view -> CGFloat in
            if index==2 {return compact ? 122:165}
            if index==3 {return compact ? 172:225}
            return view.sizeThatFits(ProposedViewSize(width:width,height:nil)).height
        }
        let minimum=heights.reduce(0,+)+gap*CGFloat(max(0,heights.count-1))
        let extra=max(0,targetHeight-minimum)
        if heights.count==6 {
            heights[2]+=extra*0.34
            heights[3]+=extra*0.66
        }
        return heights
    }
}
private func mean(_ points:[MetricPoint])->Double? {
    guard !points.isEmpty else {return nil}
    return points.reduce(0){$0+$1.value}/Double(points.count)
}
private func rate(_ n:Double?)->String {guard let n=n else {return "—"};return bytes(n)+"/с"}
private func chartDomain(_ range:DashboardRange,_ points:[MetricPoint])->ClosedRange<Date> {
    let end=max(Date(),points.map(\.date).max() ?? Date())
    return end.addingTimeInterval(-range.duration)...end
}
@MainActor private struct ResourceCard:View {
    let title:String,icon:String
    let value:Double?
    let detail:String
    let samples:[MetricPoint]
    let range:DashboardRange
    let compact:Bool
    var action:(()->Void)? = nil
    var body:some View {
        VStack(alignment:.leading,spacing:compact ? 3:6) {
            HStack(spacing:4) {
                Label(title,systemImage:icon).font(.subheadline.weight(.medium)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                if let action {
                    Spacer(minLength:0)
                    Button(action:action){Image(systemName:"ellipsis.circle")}.buttonStyle(.borderless).help("Диагностика и управление подкачкой через SSH")
                }
            }
            Text(percent(value)).font(.system(size:compact ? 23:29,weight:.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
            HStack(spacing:4) {
                Text("Сред. "+percent(mean(samples)))
                Spacer(minLength:2)
                Text("Пик "+percent(samples.map(\.value).max()))
            }.font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
            if samples.isEmpty {
                Text("Нет истории").font(.caption2).foregroundStyle(.secondary)
                    .frame(maxWidth:.infinity,minHeight:15,maxHeight:.infinity)
            } else {
                Chart(samples) { point in
                    AreaMark(x:.value("Время",point.date),y:.value("Загрузка",point.value))
                        .foregroundStyle(.linearGradient(colors:[Color.accentColor.opacity(0.28),Color.accentColor.opacity(0.02)],startPoint:.top,endPoint:.bottom))
                    LineMark(x:.value("Время",point.date),y:.value("Загрузка",point.value))
                        .foregroundStyle(Color.accentColor)
                    if samples.count==1 {PointMark(x:.value("Время",point.date),y:.value("Загрузка",point.value)).foregroundStyle(Color.accentColor)}
                }.chartXAxis(.hidden).chartYAxis(.hidden)
                    .chartXScale(domain:chartDomain(range,samples))
                    .chartYScale(domain:0...max(5,(samples.map(\.value).max() ?? 0)*1.12))
                    .frame(minHeight:15,maxHeight:.infinity)
            }
        }.frame(maxHeight:.infinity,alignment:.topLeading).panelCard(padding:compact ? 8:13)
    }
}
@MainActor private struct HistoryLines:View {
    let first:[MetricPoint],second:[MetricPoint]
    let range:DashboardRange
    let firstName:String,secondName:String
    let throughput:Bool
    var body:some View {
        if first.isEmpty && second.isEmpty {
            Text("Нет истории").foregroundStyle(.secondary).font(.caption).frame(maxWidth:.infinity,maxHeight:.infinity)
        } else {
            Chart {
                ForEach(first){p in
                    LineMark(x:.value("Время",p.date),y:.value("Значение",p.value),series:.value("Серия",firstName)).foregroundStyle(Color.accentColor)
                    if first.count==1 {PointMark(x:.value("Время",p.date),y:.value("Значение",p.value)).foregroundStyle(Color.accentColor)}
                }
                ForEach(second){p in
                    LineMark(x:.value("Время",p.date),y:.value("Значение",p.value),series:.value("Серия",secondName)).foregroundStyle(Color.secondary)
                    if second.count==1 {PointMark(x:.value("Время",p.date),y:.value("Значение",p.value)).foregroundStyle(Color.secondary)}
                }
            }.chartXScale(domain:chartDomain(range,first+second))
                .chartYScale(domain:0...max(1,((first+second).map(\.value).max() ?? 0)*1.12))
                .chartXAxis{AxisMarks(values:.automatic(desiredCount:3))}
                .chartYAxis{AxisMarks(position:.leading,values:.automatic(desiredCount:4)){a in
                    AxisGridLine()
                    AxisValueLabel {if let v=a.as(Double.self){Text(throughput ? rate(v):String(format:"%.0f",v)).font(.caption2)}}
                }}
        }
    }
}
@MainActor private struct CompactValue:View {
    let title:String,value:String,icon:String
    let compact:Bool
    var body: some View {
        HStack {
            Label(title,systemImage:icon).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
            Spacer(minLength:4)
            Text(value).font(.headline).monospacedDigit().lineLimit(1)
        }.panelCard(padding:compact ? 7:11)
    }
}
@MainActor struct StatusPill: View {
    var label:String
    var tint:Color
    init(label:String,green:Bool) {self.label=label;self.tint=green ? .green : .secondary}
    init(label:String,tint:Color) {self.label=label;self.tint=tint}
    var body: some View {
        HStack(spacing:5){
            Circle().fill(tint).frame(width:6,height:6)
            Text(label).font(.caption.weight(.medium)).lineLimit(1).foregroundStyle(Color.primary)
        }.padding(.horizontal,8).padding(.vertical,5).background(tint.opacity(0.14),in:Capsule())
    }
}
extension View {
    func panelCard(padding:CGFloat=15) -> some View {
        self.padding(padding).frame(maxWidth:.infinity,alignment:.leading)
            .background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:11))
            .overlay(RoundedRectangle(cornerRadius:11).strokeBorder(Color.primary.opacity(0.07),lineWidth:1))
    }
}

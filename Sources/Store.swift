import SwiftUI
import Combine
import AppKit

@MainActor final class AppStore: ObservableObject {
    @Published var profiles: [ServerProfile] = []
    @Published var selectedID: UUID?
    @Published var section: Section = .dashboard
    @Published var linuxObservations:[UUID:LinuxObservation]=[:]
    @Published var linuxRecent:[UUID:[LinuxSnapshot]]=[:]
    @Published var linuxArchives:[UUID:LinuxArchive]=[:]
    @Published var linuxErrors:[UUID:String]=[:]
    @Published var linuxArchiveBusy:Set<UUID>=[]
    @Published var linuxArchiveErrors:[UUID:String]=[:]
    @Published var linuxPaused:Set<UUID>=[]
    @Published var systemUpdatesReports: [UUID: SystemUpdateObservation] = [:]
    @Published var systemUpdatesErrors: [UUID: String] = [:]
    var managementSections:[Section] {
        selected?.isPanel == false ? [.dashboard,.ssh] : [.dashboard,.clients,.inbounds,.groups,.nodes,.logs,.xray,.ssh]
    }
    func clearLinux(_ id:UUID) {
        linuxObservations.removeValue(forKey:id);linuxRecent.removeValue(forKey:id)
        linuxArchives.removeValue(forKey:id);linuxErrors.removeValue(forKey:id);linuxArchiveErrors.removeValue(forKey:id)
        systemUpdatesReports.removeValue(forKey:id);systemUpdatesErrors.removeValue(forKey:id)
    }
    @Published var connected = false
    @Published private(set) var retainedSessionIDs: Set<UUID> = []
    @Published private(set) var canRetry = false
    @Published private(set) var onlineEmails: Set<String>?
    private var summaryUpdatedAt: Date?
    private var onlineUpdatedAt: Date?
    private var onlineRequestID = UUID()
    @Published var busy = false
    @Published var error: String?
    @Published var statusWarning: String?
    private var statusRequestID: UUID?
    private var consecutiveStatusFailures=0
    @Published var sshConfigurations:[UUID:SSHConfiguration]=[:] {
        didSet {
            if let data=try? JSONEncoder().encode(sshConfigurations) {
                UserDefaults.standard.set(data,forKey:"sshConfigurations")
            }
        }
    }
    @Published var sshReports:[UUID:SSHObservation]=[:]
    // Bounded, privacy-filtered manual samples for incident reports; not persisted.
    var sshLoadHistory: [UUID:[LoadSSHSnapshot]] = [:]
    @Published var sshBusy:Set<UUID>=[]
    @Published var sshLogs:[UUID:[SSHOperationLog]]=[:]
    @Published private(set) var clientSortKey:ClientSortKey = .presence
    @Published private(set) var clientSortDescending=true
    @Published var notice: String?
    @Published var status: JSONValue = .null
    @Published var clients: [ClientRow] = []
    @Published var summary: JSONValue = .null
    @Published var inbounds: [InboundRow] = []
    @Published var groups: [JSONValue] = []
    @Published var nodes: [JSONValue] = []
    @Published var logs: [String] = []
    @Published private(set) var metricHistory:[DashboardMetric:[MetricPoint]] = [:]
    @Published private(set) var localMetricHistory:[DashboardMetric:[MetricPoint]] = [:]
    @Published private(set) var historyRange:DashboardRange = .twoMinutes
    @Published private(set) var historyLoading=false
    @Published private(set) var historyUnavailable=false
    private var historyRequestID=UUID()
    @Published var lastUpdated: Date?
    @Published var page = 1
    @Published var pageSize = 25 {
        didSet {UserDefaults.standard.set(pageSize,forKey:"clientPageSize")}
    }
    @Published var filtered = 0
    @Published var search = ""
    @Published var filter = ""
    @Published var links: [String] = []
    private(set) var api: PanelAPI?
    private var generation = UUID()
    private var pollTask: Task<Void,Never>?
    private var wsTask: Task<Void,Never>?
    // The same PanelAPI (and its private cookie jar) stays alive per profile.
    private var sessions: [UUID:PanelAPI] = [:]
    private var activationTask: Task<Void,Never>?
    private var didRestoreLastSelection = false
    private var manuallyDisconnected = Set<UUID>()
    private var clientRequestID = UUID()
    private var allClients: [ClientRow] = []
    private var lastSeen: [String:Double] = [:]
    private var clientListLoaded = false
    private var appliedClientFilter = ""
    @Published private(set) var serverOperations: Set<UUID> = []
    @Published var panelUpdateRuns: [UUID:String] = [:] {
        didSet {
            if let data=try? JSONEncoder().encode(panelUpdateRuns) {
                UserDefaults.standard.set(data,forKey:"pendingPanelUpdateRuns")
            }
        }
    }
    @Published var operationMessages: [UUID:String] = [:]

    func beginServerOperation(_ id:UUID) -> Bool {
        guard selectedID == id, connected, !busy, !sshBusy.contains(id), !serverOperations.contains(id) else {return false}
        serverOperations.insert(id)
        return true
    }
    func beginSSHOperation(_ id:UUID) -> Bool {
        guard selected?.isPanel == true,selectedID==id,!busy,!serverOperations.contains(id),panelUpdateRuns[id]==nil else {return false}
        serverOperations.insert(id)
        return true
    }
    func endServerOperation(_ id:UUID) {serverOperations.remove(id)}
    var serverOperationActive:Bool {selectedID.map{serverOperations.contains($0)} ?? false}


    init() {
        let savedPageSize=UserDefaults.standard.integer(forKey:"clientPageSize")
        if [15,25,50,100,150].contains(savedPageSize) {pageSize=savedPageSize}
        if let data = UserDefaults.standard.data(forKey:"panelProfiles"), let stored = try? JSONDecoder().decode([ServerProfile].self, from:data) { profiles = stored }
        if let data=UserDefaults.standard.data(forKey:"pendingPanelUpdateRuns"),
           let runs=try? JSONDecoder().decode([UUID:String].self,from:data) {panelUpdateRuns=runs}
        if let data=UserDefaults.standard.data(forKey:"sshConfigurations"),
           let saved=try? JSONDecoder().decode([UUID:SSHConfiguration].self,from:data) {
            sshConfigurations=saved.filter { key,value in
                profiles.contains(where:{$0.id==key && $0.bindingAddress==value.panelAddress && ($0.isPanel || $0.address==value.host)}) && value.valid
            }
        }
        manuallyDisconnected = Set((UserDefaults.standard.stringArray(forKey:"disconnectedPanels") ?? []).compactMap { UUID(uuidString:$0) })
    }
    var selected: ServerProfile? { profiles.first { $0.id == selectedID } }
    var statusTitle: String {
        if let p=selected,!p.isPanel {
            if linuxPaused.contains(p.id) {return "Приостановлено"}
            if sshBusy.contains(p.id) {return "SSH · опрос"}
            if linuxErrors[p.id] != nil {return "SSH · нет связи"}
            if let sample=linuxObservations[p.id] {return Date().timeIntervalSince(sample.receivedAt)<90 ? "SSH · подключено":"SSH · кеш"}
            return "SSH · не подключено"
        }
        if connected { return "Подключено" }
        return busy ? "Подключение…" : "Не подключено"
    }
    private func panelErrorMessage(_ error:Error)->String {
        let ns=error as NSError
        if ns.domain==NSURLErrorDomain && ns.code==NSURLErrorTimedOut {
            return "Панель не ответила вовремя. Проверьте соединение и состояние сервера. Если выполнялось изменение, сначала проверьте его результат."
        }
        return error.localizedDescription
    }
    private func persist() {
        if let data = try? JSONEncoder().encode(profiles) { UserDefaults.standard.set(data, forKey:"panelProfiles") }
    }
    private func persistDisconnects() {
        UserDefaults.standard.set(manuallyDisconnected.map(\.uuidString),forKey:"disconnectedPanels")
    }
    private func persistSelection() {
        if let id=selectedID { UserDefaults.standard.set(id.uuidString,forKey:"selectedPanelID") }
        else { UserDefaults.standard.removeObject(forKey:"selectedPanelID") }
    }
    func restoreLastSelection() {
        guard !didRestoreLastSelection else { return }
        didRestoreLastSelection=true
        guard let raw=UserDefaults.standard.string(forKey:"selectedPanelID"), let id=UUID(uuidString:raw),
              profiles.contains(where:{$0.id==id}) else { return }
        select(id)
    }
    private func dropSession(_ id: UUID, forgetCookies: Bool) {
        let saved=sessions.removeValue(forKey:id)
        saved?.close()
        if let current=api, current.profile.id==id {
            if saved !== current { current.close() }
            api=nil
            connected=false
        }
        retainedSessionIDs=Set(sessions.keys)
        if forgetCookies { Secrets.remove(Secrets.sessionKey(id)) }
    }
    private func snapshotCookies(_ client:PanelAPI, for p:ServerProfile) {
        guard p.rememberSession == true, p.auth == .password else {return}
        do {try client.persistCookies(for:p)}
        catch {notice="Подключено, но сессия не сохранена в Keychain."}
    }
    // Clear all displayed data and cancel work for the previous selection.
    // Only invalidate an API if it has not completed authentication.
    private func clearVisible() {
        generation = UUID(); clientRequestID = UUID(); onlineRequestID = UUID();historyRequestID=UUID()
        activationTask?.cancel(); activationTask=nil
        pollTask?.cancel(); pollTask = nil; wsTask?.cancel(); wsTask = nil
        if let current=api {
            if sessions[current.profile.id] === current {
                if connected, let p=selected {snapshotCookies(current,for:p)}
            } else { current.close() }
        }
        api=nil; connected=false; busy=false; canRetry=false; error=nil; notice=nil
        statusRequestID=nil;statusWarning=nil;consecutiveStatusFailures=0
        clientSortKey = .presence;clientSortDescending=true
        status = .null; clients=[]; allClients=[]; lastSeen=[:]; clientListLoaded=false; appliedClientFilter=""; summary = .null; onlineEmails=nil; summaryUpdatedAt=nil;onlineUpdatedAt=nil
        inbounds=[]; groups=[]; nodes=[]; logs=[]; links=[]; metricHistory=[:];localMetricHistory=[:];historyLoading=false;historyUnavailable=false;lastUpdated=nil
        page=1; filtered=0; search=""; filter=""
    }
    func select(_ id: UUID?, force: Bool = false) {
        guard force || id != selectedID else { return }
        clearVisible(); selectedID=id; section = .dashboard
        persistSelection()
        guard let p=selected else {return}
        if !p.isPanel {linuxPaused.remove(p.id);return}
        guard !manuallyDisconnected.contains(p.id) else { return }
        let mark=generation
        busy=true
        activationTask=Task { [weak self] in
            guard let self=self else {return}
            await self.resume(p,mark:mark)
        }
    }
    func retryConnection() {
        guard let id=selectedID else {return}
        select(id,force:true)
    }
    func disconnect() {
        guard !serverOperationActive else{return}
        if let p=selected,!p.isPanel {linuxPaused.insert(p.id);clearVisible();return}
        if let id=selectedID {
            manuallyDisconnected.insert(id);persistDisconnects()
            dropSession(id,forgetCookies:true)
        }
        clearVisible()
    }
    func remove(_ p: ServerProfile) {
        guard !serverOperations.contains(p.id),!sshBusy.contains(p.id),!linuxArchiveBusy.contains(p.id) else{return}
        clearLinux(p.id);linuxPaused.remove(p.id)
        panelUpdateRuns.removeValue(forKey:p.id);operationMessages.removeValue(forKey:p.id)
        sshConfigurations.removeValue(forKey:p.id);sshReports.removeValue(forKey:p.id);sshLogs.removeValue(forKey:p.id);sshLoadHistory.removeValue(forKey:p.id)
        dropSession(p.id,forgetCookies:true)
        if selectedID == p.id { select(nil) }
        profiles.removeAll { $0.id == p.id }; persist()
        manuallyDisconnected.remove(p.id);persistDisconnects()
        Secrets.remove("panel."+p.id.uuidString+".token")
        Secrets.remove("panel."+p.id.uuidString+".password")
    }
    // Changed identity cannot inherit the prior profile's token or cookie jar.
    func saveProfile(_ p: ServerProfile) throws {
        try p.validateAddress()
        guard !sshBusy.contains(p.id),!linuxArchiveBusy.contains(p.id),!serverOperations.contains(p.id) else {throw AppError.message("Дождитесь завершения серверной операции.")}
        if let index = profiles.firstIndex(where:{ $0.id == p.id }) {
            let prior=profiles[index]
            if prior.bindingAddress != p.bindingAddress || prior.serverKind != p.serverKind {
                clearLinux(p.id)
                sshConfigurations.removeValue(forKey:p.id);sshReports.removeValue(forKey:p.id);sshLogs.removeValue(forKey:p.id);sshLoadHistory.removeValue(forKey:p.id)
            }
            if !prior.sameLogin(as:p) {
                panelUpdateRuns.removeValue(forKey:p.id);operationMessages.removeValue(forKey:p.id)
                dropSession(p.id,forgetCookies:true)
                Secrets.remove(Secrets.key(prior))
            }
            if p.rememberSession != true {Secrets.remove(Secrets.sessionKey(p.id))}
            if p.auth == .password && !p.rememberPassword {Secrets.remove(Secrets.key(p))}
            profiles[index]=p
        } else { profiles.append(p) }
        persist()
    }
    private func activate(_ client:PanelAPI, profile p:ServerProfile, initial:JSONValue, mark:UUID) async {
        guard generation == mark, api === client, !Task.isCancelled else {return}
        sessions[p.id]=client; retainedSessionIDs=Set(sessions.keys)
        connected=true; busy=false;canRetry=false;status=initial;lastUpdated=Date();addMetric(initial)
        snapshotCookies(client,for:p)
        if section == .dashboard {await refreshSummary();await refreshHistory()} else {await refreshSection()}
        guard generation == mark, connected else {return}
        startPolling()
    }
    private func resume(_ p:ServerProfile, mark:UUID) async {
        defer {if generation == mark {busy=false}}
        guard generation == mark, !Task.isCancelled else {return}
        do {
            let client:PanelAPI
            if let cached=sessions[p.id],cached.profile.sameLogin(as:p) {
                client=cached
            } else if p.auth == .token, let token=Secrets.get(Secrets.key(p)), !token.isEmpty {
                client=try PanelAPI(profile:p,token:token)
            } else if p.auth == .password, p.rememberSession == true, let encoded=Secrets.get(Secrets.sessionKey(p.id)) {
                let restored=try PanelAPI(profile:p)
                guard restored.restoreCookies(encoded) else {
                    restored.close();Secrets.remove(Secrets.sessionKey(p.id));return
                }
                client=restored
            } else {return}
            api=client;canRetry=true
            let initial=try await client.status()
            if p.auth == .password {try await client.renewCSRF()}
            guard generation == mark, !Task.isCancelled else {return}
            await activate(client,profile:p,initial:initial,mark:mark)
        } catch {
            guard generation == mark, !Task.isCancelled else {return}
            if needsLogin(error) {
                dropSession(p.id,forgetCookies:true);canRetry=false
                manuallyDisconnected.insert(p.id);persistDisconnects()
                self.notice="Сессия истекла или доступ отклонён. Войдите заново."
            } else {
                if let current=api, sessions[p.id] !== current {current.close();api=nil}
                self.error=panelErrorMessage(error)
            }
        }
    }
    private func needsLogin(_ error:Error) -> Bool {
        guard let e=error as? AppError else {return false}
        switch e {
        case .unauthorized,.invalidResponse:return true
        case .http(let code):return (300...399).contains(code)
        default:return false
        }
    }
    func connect(_ p: ServerProfile, secret: String, otp: String) async {
        guard p.isPanel,!serverOperations.contains(p.id) else{return}
        clearVisible(); selectedID=p.id; busy=true
        persistSelection()
        manuallyDisconnected.remove(p.id);persistDisconnects()
        dropSession(p.id,forgetCookies:true)
        let mark=generation
        do {
            try saveProfile(p)
            let client = try PanelAPI(profile:p, token:p.auth == .token ? secret : nil)
            api=client
            if p.auth == .password { try await client.login(password:secret,otp:otp) }
            let initial = try await client.status()
            guard mark == generation, api === client else { return }
            if p.auth == .token || p.rememberPassword {
                do { try Secrets.store(secret,key:Secrets.key(p)) }
                catch { notice = "Подключено, но данные не сохранены в Keychain." }
            } else { Secrets.remove(Secrets.key(p)) }
            await activate(client,profile:p,initial:initial,mark:mark)
        } catch {
            guard mark == generation else { return }
            dropSession(p.id,forgetCookies:true);connected=false;busy=false
            self.error=panelErrorMessage(error)
        }
    }
    private func startPolling() {
        pollTask?.cancel()
        let mark=generation
        pollTask=Task { [weak self] in
            var tick=0
            while !Task.isCancelled {
                let delay=min(30,5*(1+min(5,self?.consecutiveStatusFailures ?? 0)))
                try? await Task.sleep(nanoseconds:UInt64(delay)*1_000_000_000)
                guard !Task.isCancelled, let self=self, self.generation == mark, self.connected else { return }
                if self.serverOperationActive {continue}
                guard await self.refreshStatus() else {continue}
                tick += 1
                if self.section == .clients && !self.busy {
                    if tick % 6 == 0 {
                        await self.refreshClients()
                        if tick % 12 == 0,self.generation==mark {await self.refreshInbounds(reportErrors:false)}
                    }
                    else {await self.refreshOnlinePresence()}
                }
                if tick % 2 == 0 && self.section == .dashboard {await self.refreshHistory()}
                if tick % 3 == 0 && (self.section == .dashboard || self.section == .clients) { await self.refreshSummary() }
            }
        }
        // Polling is the reliable fallback for both session and token authentication.
    }
    @discardableResult func refreshStatus() async -> Bool {
        guard let api=api, connected, statusRequestID==nil else { return false }
        let mark=generation, requestID=UUID()
        statusRequestID=requestID
        defer {if statusRequestID==requestID {statusRequestID=nil}}
        do {
            let newStatus=try await api.status()
            guard mark == generation, !Task.isCancelled else { return false }
            status=newStatus; lastUpdated=Date(); addMetric(newStatus)
            statusWarning=nil;consecutiveStatusFailures=0
            return true
        } catch {
            guard mark == generation, !Task.isCancelled else { return false }
            if needsLogin(error),let id=selectedID {
                dropSession(id,forgetCookies:true);pollTask?.cancel();canRetry=false
                manuallyDisconnected.insert(id);persistDisconnects()
                statusWarning=nil
                self.notice="Сессия истекла или доступ отклонён. Войдите заново."
            } else {
                consecutiveStatusFailures=min(5,consecutiveStatusFailures+1)
                let ns=error as NSError
                if ns.domain==NSURLErrorDomain && ns.code==NSURLErrorTimedOut {
                    statusWarning="Панель не ответила вовремя. Показаны последние полученные данные; повторим запрос автоматически."
                } else {
                    statusWarning="Не удалось обновить состояние панели: "+error.localizedDescription
                }
            }
            return false
        }
    }
    private func addMetric(_ value: JSONValue) {
        let now=Date()
        for metric in DashboardMetric.allCases {
            guard let v=metric.snapshot(value),v.isFinite,v>=0 else {continue}
            var points=localMetricHistory[metric] ?? []
            points.append(MetricPoint(date:now,value:v))
            localMetricHistory[metric]=Array(points.suffix(720))
        }
    }
    func changeHistoryRange(_ range:DashboardRange) {
        guard range != historyRange else {return}
        historyRange=range
        metricHistory=[:];historyUnavailable=false;historyRequestID=UUID()
        Task{await refreshHistory()}
    }
    func points(_ metric:DashboardMetric)->[MetricPoint] {
        let remote=metricHistory[metric] ?? []
        if !remote.isEmpty {return remote}
        let cutoff=Date().addingTimeInterval(-historyRange.duration)
        return (localMetricHistory[metric] ?? []).filter{$0.date>=cutoff}
    }
    func refreshHistory() async {
        guard let api=api,connected else {return}
        let mark=generation, requestID=UUID(),range=historyRange
        historyRequestID=requestID;historyLoading=true
        defer {if generation==mark && historyRequestID==requestID {historyLoading=false}}
        do {
            let result=try await api.overviewHistory(bucket:range.rawValue)
            guard generation==mark,historyRequestID==requestID,range==historyRange,!Task.isCancelled else {return}
            guard case .object = result else {throw AppError.invalidResponse}
            var parsed:[DashboardMetric:[MetricPoint]]=[:]
            for metric in DashboardMetric.allCases {
                let rows=result[metric.rawValue].array
                let samples:[MetricPoint]=rows.compactMap{row in
                    guard let timestamp=row["t"].optionalNumber,let value=row["v"].optionalNumber,
                          timestamp.isFinite,value.isFinite,timestamp>0,value>=0 else {return nil}
                    let seconds=timestamp>1_000_000_000_000 ? timestamp/1000 : timestamp
                    return MetricPoint(date:Date(timeIntervalSince1970:seconds),value:value)
                }
                parsed[metric]=samples.sorted(by:{$0.date<$1.date})
            }
            metricHistory=parsed;historyUnavailable=parsed.values.allSatisfy{$0.isEmpty}
        }catch{
            if generation==mark && historyRequestID==requestID && !Task.isCancelled {
                // Keep an already-loaded series for this period. Live samples
                // remain available if the history endpoint is restricted.
                historyUnavailable=true
            }
        }
    }
    func refreshSummary() async {
        guard let api=api, connected else { return }
        let mark=generation
        do {
            let result=try await api.clients(page:1,size:1,search:"",filter:"")
            guard generation == mark else { return }; summary=result["summary"]; summaryUpdatedAt=Date()
        } catch { if generation == mark && !Task.isCancelled { notice="Сводка клиентов недоступна: "+error.localizedDescription } }
    }
    func refreshDashboard() async {
        guard await refreshStatus() else {return}
        await refreshSummary()
        await refreshHistory()
    }
    func refreshClients() async {
        guard let api=api, connected else { return }
        let mark=generation
        let requestID=UUID(); clientRequestID=requestID
        busy=true
        defer { if generation == mark && clientRequestID == requestID { busy=false } }
        do {
            // The API has no compound presence + last-seen ordering. Fetch slim
            // rows in stable ID order, then sort the complete filtered result.
            let searchTerm=search, filterTerm=filter
            var rows:[ClientRow]=[]
            var seen=Set<String>()
            var current=1
            while true {
                let result=try await api.clients(page:current,size:200,search:searchTerm,filter:filterTerm == "online" ? "" : filterTerm)
                guard mark == generation, clientRequestID == requestID, !Task.isCancelled else {return}
                guard case .array(let items)=result["items"], result["filtered"].notNull else {throw AppError.invalidResponse}
                if current == 1 {summary=result["summary"];summaryUpdatedAt=Date()}
                for item in items {
                    let row=ClientRow(raw:item)
                    if !row.email.isEmpty, seen.insert(row.email).inserted {rows.append(row)}
                }
                if items.count < 200 || current*200 >= result["filtered"].int {break}
                current += 1
            }
            allClients=rows;appliedClientFilter=filterTerm;clientListLoaded=true
            await refreshOnlinePresence()
            guard mark == generation,clientRequestID == requestID,!Task.isCancelled else {return}
            renderClientPage()
        } catch { if mark == generation && clientRequestID == requestID && !Task.isCancelled { self.error=panelErrorMessage(error) } }
    }
    enum Presence {case online,offline,unknown}
    func lastActivity(for row:ClientRow)->Double {
        let v=lastSeen[row.email] ?? row.raw["traffic"]["lastOnline"].number
        guard v.isFinite,v>=0 else{return 0}
        return v > 1_000_000_000_000 ? v/1000 : v
    }
    func sortClients(by key:ClientSortKey) {
        if clientSortKey==key {clientSortDescending.toggle()}
        else {clientSortKey=key;clientSortDescending=key.initialDescending}
        page=1;renderClientPage()
    }
    func resetClientSort() {
        clientSortKey = .presence;clientSortDescending=true;page=1;renderClientPage()
    }
    private func accessSortRank(_ c:ClientRow,now:Date)->Int {
        if !c.enabled {return 3}
        if c.expiryDate.map({$0<=now})==true {return 2}
        if c.quotaExhausted {return 1}
        return 0
    }
    func renderClientPage() {
        guard clientListLoaded else {return}
        let ranks:[String:Int]=Dictionary(uniqueKeysWithValues:allClients.map {row in
            let rank:Int
            switch presence(for:row.email) {case .online:rank=0;case .offline:rank=1;case .unknown:rank=2}
            return (row.email,rank)
        })
        let candidates=appliedClientFilter == "online" ? allClients.filter{ranks[$0.email]==0} : allClients
        let descending=clientSortDescending
        let key=clientSortKey
        let now=Date()
        let names=Dictionary(inbounds.map{($0.id,$0.title.isEmpty ? "#"+String($0.id):$0.title)},uniquingKeysWith:{first,_ in first})
        var entries:[(row:ClientRow,sort:ClientSortRecord)]=[]
        entries.reserveCapacity(candidates.count)
        for row in candidates {
            let inbound:String?=row.inboundIDs.first.map{names[$0] ?? "#"+String($0)}
            let record=ClientSortRecord(email:row.email,presence:ranks[row.email] ?? 2,lastActivity:lastActivity(for:row),
                                        inbound:inbound,traffic:row.trafficTotal,
                                        expiry:ClientSortRecord.expiryValue(row.raw["expiryTime"].optionalNumber),
                                        ipLimit:ClientSortRecord.limitValue(row.raw["limitIp"].optionalNumber),
                                        hwidLimit:ClientSortRecord.limitValue(row.raw["limitHwid"].optionalNumber),
                                        access:accessSortRank(row,now:now))
            entries.append((row,record))
        }
        entries.sort {ClientSortRecord.less($0.sort,$1.sort,key:key,descending:descending)}
        let rows=entries.map{$0.row}
        filtered=rows.count
        page=min(max(1,page),max(1,(filtered+pageSize-1)/pageSize))
        clients=Array(rows.dropFirst((page-1)*pageSize).prefix(pageSize))
    }
    func presence(for email:String) -> Presence {
        if let list=onlineEmails, let updated=onlineUpdatedAt, Date().timeIntervalSince(updated)<30 {
            return list.contains(email) ? .online : .offline
        }
        // Summary email arrays are capped at 200. Only use negative membership
        // if the list is demonstrably complete and fresh.
        guard let updated=summaryUpdatedAt, Date().timeIntervalSince(updated)<30,
              case .array(let rows)=summary["online"] else {return .unknown}
        let list=Set(rows.map(\.text))
        if list.contains(email) {return .online}
        guard summary["onlineCount"].notNull, summary["onlineCount"].int==list.count else {return .unknown}
        return .offline
    }
    func refreshOnlinePresence() async {
        guard let api=api,connected else {return}
        let mark=generation
        let requestID=UUID();onlineRequestID=requestID
        do {
            let result=try await api.onlineClients()
            guard generation==mark, onlineRequestID==requestID, !Task.isCancelled else {return}
            onlineEmails=result;onlineUpdatedAt=Date()
        } catch {
            guard generation==mark,onlineRequestID==requestID,!Task.isCancelled else {return}
            // A restricted monitor token may lack this endpoint. Fall back only
            // to a fresh, complete summary; otherwise show 'Unknown'.
            onlineEmails=nil;onlineUpdatedAt=nil
        }
        if let times=try? await api.lastOnline(), generation==mark, onlineRequestID==requestID, !Task.isCancelled {
            lastSeen=times
        }
        if generation==mark,onlineRequestID==requestID,!Task.isCancelled {renderClientPage()}
    }
    func refreshInbounds(reportErrors:Bool=true) async {
        guard let api=api, connected else { return }
        let mark=generation
        do { let rows=try await api.inbounds(); if generation == mark { inbounds=rows; if clientSortKey == .inbounds {renderClientPage()} } }
        catch { if reportErrors && generation == mark && !Task.isCancelled { self.error=panelErrorMessage(error) } }
    }
    func refreshSection() async {
        if let p=selected,!p.isPanel {
            if section == .dashboard {await refreshLinux(p)}
            return
        }
        guard let api=api, connected, !serverOperationActive else { return }
        let mark=generation
        do {
            switch section {
            case .dashboard: await refreshDashboard()
            case .clients:
                await refreshClients()
                if generation==mark {await refreshInbounds(reportErrors:false)}
            case .inbounds: await refreshInbounds()
            case .groups:
                let result=try await api.get(["panel","api","clients","groups"])
                if generation == mark { groups=result.array }
            case .nodes:
                let result=try await api.get(["panel","api","nodes","list"])
                if generation == mark { nodes=result.array }
            case .logs:
                let result=try await api.call(["panel","api","server","logs","150"],method:"POST",
                    form:[.init(name:"level",value:""),.init(name:"syslog",value:"false")])
                if generation == mark { logs=result.array.map(\.text) }
            case .xray: await refreshStatus()
            case .ssh,.vpn,.settings,.updates,.data: break
            }
        } catch { if mark == generation && !Task.isCancelled { self.error=panelErrorMessage(error) } }
    }
    func mutate(_ path: [String], body: JSONValue? = nil, query: [URLQueryItem] = []) async -> Bool {
        guard let api=api, connected, !serverOperationActive else { return false }
        let mark=generation; busy=true
        defer { if mark == generation { busy=false } }
        do {
            try await api.call(path,method:"POST",query:query,body:body)
            guard mark == generation else { return false }
            notice="Изменения сохранены."
            await refreshSection()
            return true
        } catch { if mark == generation { self.error=panelErrorMessage(error) }; return false }
    }
    func getLinks(email: String) async -> [String] {
        guard let api=api, connected else { return [] }
        let mark=generation
        do {
            let result=try await api.get(["panel","api","clients","links",email])
            return mark == generation ? result.array.map(\.text) : []
        } catch { if mark == generation { self.error=panelErrorMessage(error) }; return [] }
    }
}
struct MetricPoint: Identifiable {
    var id=UUID()
    var date: Date
    var value: Double
}

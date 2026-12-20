import SwiftUI
import AppKit

@main @MainActor struct ThreeXUISTApp: App {
    @StateObject private var store = AppStore()
    @StateObject private var vpn = VPNProfiles()
    @StateObject private var updater = AppUpdateStore()
    @AppStorage("appearance") private var theme: AppTheme = .system
    var body: some Scene {
        WindowGroup("3xuist") {
            MainView()
                .environmentObject(store)
                .environmentObject(vpn)
                .environmentObject(updater)
                .preferredColorScheme(theme.colorScheme)
                .frame(minWidth:900,minHeight:620)
        }
        .defaultSize(width:1120,height:750)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Проверить обновления приложения…") {
                    updater.show()
                    Task { await updater.check(force:true) }
                }
            }
            CommandGroup(after: .sidebar) {
                Button("Обновить") { Task { await store.refreshSection() } }.keyboardShortcut("r",modifiers:.command)
                Button("Дашборд") { store.section = .dashboard }.keyboardShortcut("1",modifiers:.command)
                Button("Клиенты") { store.section = .clients }.keyboardShortcut("2",modifiers:.command).disabled(store.selected?.isPanel == false)
                Button("VPN") { store.section = .vpn }.keyboardShortcut("3",modifiers:.command)
            }
        }
        Settings {
            SettingsPage().environmentObject(store).preferredColorScheme(theme.colorScheme).frame(width:520,height:320)
        }
    }
}

@MainActor struct MainView: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var vpn: VPNProfiles
    @EnvironmentObject var updater: AppUpdateStore
    @AppStorage("appearance") var theme: AppTheme = .system
    @State private var profileEditor: ServerProfile?
    @State private var removeProfile: ServerProfile?
    var body: some View {
        NavigationSplitView {
            VStack(spacing:0) {
                HStack {
                    Text("Серверы").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Button { profileEditor=ServerProfile(name:"",address:"") } label: { Image(systemName:"plus") }
                        .buttonStyle(.borderless).help("Добавить сервер")
                }.padding(.horizontal,13).padding(.top,12).padding(.bottom,5)
                ScrollView {
                    VStack(alignment:.leading,spacing:4) {
                        if store.profiles.isEmpty {
                            Button {profileEditor=ServerProfile(name:"",address:"")} label:{Label("Подключить сервер",systemImage:"plus.circle")}
                                .buttonStyle(.plain).foregroundStyle(.secondary).padding(8)
                        }
                        ForEach(store.profiles) { p in
                            serverRow(name:p.name,symbol:p.serverKind.symbol,selected:store.selectedID==p.id,retained:store.retainedSessionIDs.contains(p.id)) { store.select(p.id) }
                                .contextMenu {
                                    Button("Подключиться / редактировать") { profileEditor=p }.disabled(store.serverOperations.contains(p.id) || store.sshBusy.contains(p.id) || store.linuxArchiveBusy.contains(p.id))
                                    Button("Удалить",role:.destructive) { removeProfile=p }.disabled(store.serverOperations.contains(p.id) || store.sshBusy.contains(p.id) || store.linuxArchiveBusy.contains(p.id))
                                }
                        }
                        if !store.profiles.isEmpty {
                            Button {profileEditor=ServerProfile(name:"",address:"")} label:{Label("Добавить сервер",systemImage:"plus.circle")}
                                .buttonStyle(.plain).foregroundStyle(.secondary).padding(8)
                        }
                    }.padding(.horizontal,9)
                }.frame(maxHeight:150)
                Divider().padding(.vertical,8)
                List(selection:Binding<Section?>(get:{store.section},set:{if let v=$0 {store.section=v}})) {
                    SwiftUI.Section("Управление") {
                        ForEach(store.managementSections) { item in Label(item.title,systemImage:item.symbol).tag(item) }
                    }
                    SwiftUI.Section("Приложение") {
                        ForEach([Section.vpn,.updates,.data,.settings]) { item in Label(item.title,systemImage:item.symbol).tag(item) }
                    }
                }.listStyle(.sidebar)
                Divider()
                HStack(spacing:6) {
                    Circle().fill(store.connected || (store.selectedID.map{store.linuxObservations[$0] != nil && store.linuxErrors[$0] == nil && !store.linuxPaused.contains($0)} ?? false) ? Color.green : Color.gray).frame(width:7,height:7)
                    Text(store.statusTitle).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(AppVersion.current).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }.padding(12)
            }.navigationSplitViewColumnWidth(min:190,ideal:210,max:260)
        } detail: {
            VStack(spacing:0) {
                if let notice=store.notice {
                    HStack { Text(notice).font(.caption); Spacer(); Button {store.notice=nil} label:{Image(systemName:"xmark.circle")}.buttonStyle(.borderless) }
                        .padding(9).background(Color(nsColor:.controlBackgroundColor))
                }
                if let message=store.statusWarning {
                    HStack {
                        Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(message).font(.callout)
                        Spacer()
                        Button("Повторить") {Task {await store.refreshStatus()}}.disabled(!store.connected || store.serverOperationActive)
                        Button {store.statusWarning=nil} label:{Image(systemName:"xmark")}.buttonStyle(.borderless)
                    }.padding(9).background(Color.orange.opacity(0.10))
                }
                if let error=store.error {
                    HStack { Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.orange); Text(error).font(.callout).textSelection(.enabled); Spacer(); Button {store.error=nil} label:{Image(systemName:"xmark")}.buttonStyle(.borderless) }
                        .padding(10).background(Color.orange.opacity(0.10))
                }
                if let p=store.selected,!p.isPanel,store.managementSections.contains(store.section) {
                    if store.section == .dashboard {
                        LinuxMonitorView(profile:p,edit:{profileEditor=p}).id(store.sshConfiguration(p))
                    } else {
                        LinuxSSHView(profile:p,edit:{profileEditor=p})
                    }
                } else if !store.connected && ![Section.ssh,.vpn,.settings,.updates,.data].contains(store.section) {
                    ServerWelcomeView(editProfile:{profileEditor=$0})
                } else {
                    switch store.section {
                    case .dashboard: DashboardView()
                    case .clients: ClientsView()
                    case .inbounds: InboundsView()
                    case .groups: DataListView(title:"Группы",kind:.groups)
                    case .nodes: DataListView(title:"Ноды",kind:.nodes)
                    case .logs: LogsView()
                    case .xray: XrayView()
                    case .ssh: SSHManagementView()
                    case .vpn: VPNView()
                    case .updates: UpdatesView()
                    case .data: DataBackupView()
                    case .settings: SettingsPage()
                    }
                }
            }
            .id(store.selectedID)
            .background(Color(nsColor:.windowBackgroundColor))
            .navigationTitle(store.section.title)
            .toolbar {
                ToolbarItemGroup(placement:.primaryAction) {
                    if store.connected {
                        Button {store.disconnect()} label:{Image(systemName:"rectangle.portrait.and.arrow.right")}.disabled(store.serverOperationActive).help("Завершить сохранённую сессию этой панели на Mac")
                    }
                    Button { Task { await store.refreshSection() } } label: {
                        if store.busy { ProgressView().controlSize(.small) } else { Image(systemName:"arrow.clockwise") }
                    }.disabled(store.busy || store.serverOperationActive || (store.selected?.isPanel == false ? (store.selectedID.map{store.sshBusy.contains($0) || store.linuxPaused.contains($0)} ?? true) : !store.connected)).help("Обновить")
                    Menu {
                        ForEach(AppTheme.allCases) { t in Button {theme=t} label:{ if theme==t {Label(t.title,systemImage:"checkmark")} else {Text(t.title)} } }
                    } label: { Image(systemName:theme == .dark ? "moon.fill" : (theme == .light ? "sun.max" : "circle.lefthalf.filled")) }.help("Оформление")
                }
            }
        }
        .task {store.restoreLastSelection()}
        .task {await updater.automaticChecks()}
        .sheet(isPresented:$updater.presented) {AppUpdateSheet(updater:updater)}
        .task(id:store.section) { await store.refreshSection() }
        .sheet(item:$profileEditor) { profile in ProfileEditor(profile:profile) }
        .alert("Удалить профиль сервера?",isPresented:Binding(get:{removeProfile != nil},set:{if !$0 {removeProfile=nil}})) {
            Button("Отмена",role:.cancel){removeProfile=nil}
            Button("Удалить",role:.destructive) {if let p=removeProfile {store.remove(p)};removeProfile=nil}
        } message: {Text("Настройки и сохранённые данные входа будут удалены только с этого Mac. Сервер не изменится.")}
    }
    func serverRow(name:String,symbol:String,selected:Bool,retained:Bool=false,action:@escaping ()->Void) -> some View {
        Button(action:action) {
            HStack(spacing:8) {
                Image(systemName:symbol).frame(width:18);Text(name).lineLimit(1);Spacer()
                if retained {Circle().fill(selected ? Color.white.opacity(0.85) : Color.blue).frame(width:6,height:6).help("Авторизация сохранена в текущем сеансе приложения")}
            }
                .padding(.horizontal,9).padding(.vertical,7)
                .background(selected ? Color.accentColor : Color.clear,in:RoundedRectangle(cornerRadius:7))
                .foregroundStyle(selected ? Color.white : Color.primary)
        }.buttonStyle(.plain)
    }
}
@MainActor struct ServerWelcomeView: View {
    @EnvironmentObject var store:AppStore
    let editProfile:(ServerProfile)->Void
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                Image(systemName:"server.rack").font(.system(size:42,weight:.light)).foregroundStyle(.secondary)
                Text(store.profiles.isEmpty ? "Подключите первый сервер" : "Выберите сервер").font(.largeTitle.weight(.semibold))
                Text(store.profiles.isEmpty ? "Добавьте панель 3x-ui, Telegram Proxy или Linux-сервер." : "Подключитесь к одному из сохранённых серверов или добавьте новый.").foregroundStyle(.secondary)
                ForEach(store.profiles) { p in
                    HStack(spacing:12) {
                        Image(systemName:"server.rack").foregroundStyle(.secondary)
                        VStack(alignment:.leading,spacing:3) {
                            Text(p.name).font(.headline)
                            Text(p.isPanel ? (p.baseURL?.host ?? "Панель 3x-ui") : p.serverKind.title+" · "+p.address).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if store.selectedID==p.id && store.busy {
                            ProgressView().controlSize(.small)
                        } else if store.selectedID==p.id {
                            if store.canRetry {Button("Повторить"){store.retryConnection()}}
                            Button("Войти"){editProfile(p)}.buttonStyle(.borderedProminent).disabled(store.serverOperations.contains(p.id) || store.sshBusy.contains(p.id) || store.linuxArchiveBusy.contains(p.id))
                        } else {
                            Button("Подключиться"){store.select(p.id)}.buttonStyle(.bordered)
                        }
                    }.panelCard()
                }
                Button {editProfile(ServerProfile(name:"",address:""))} label:{
                    Label(store.profiles.isEmpty ? "Подключить сервер" : "Подключить новый сервер",systemImage:"plus")
                }.buttonStyle(.borderedProminent)
            }.frame(maxWidth:580,alignment:.leading).padding(30).frame(maxWidth:.infinity)
        }.frame(maxHeight:.infinity)
    }
}
@MainActor struct ProfileEditor: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    @State var profile: ServerProfile
    @State private var secret = ""
    @State private var otp = ""
    @State private var ssh = SSHConfiguration()
    @State private var error: String?
    var body: some View {
        VStack(alignment:.leading,spacing:17) {
            Text("Подключение к серверу").font(.title2.weight(.semibold))
            Form {
                TextField("Название",text:$profile.name).textFieldStyle(.roundedBorder)
                Picker("Тип сервера",selection:Binding(get:{profile.serverKind},set:{profile.kind=$0})) {
                    ForEach(ServerKind.allCases){Text($0.title).tag($0)}
                }.disabled(store.profiles.contains(where:{$0.id==profile.id}))
                if profile.isPanel {
                TextField("HTTPS-адрес + base path",text:$profile.address).textFieldStyle(.roundedBorder)
                Picker("Авторизация",selection:$profile.auth) {ForEach(AuthMode.allCases){Text($0.title).tag($0)}}
                if profile.auth == .password {
                    TextField("Логин",text:$profile.username)
                    SecureField("Пароль",text:$secret)
                    SecureField("Код 2FA (если включён)",text:$otp)
                    Toggle("Сохранить пароль в Keychain",isOn:$profile.rememberPassword)
                    Toggle("Восстанавливать сессию после запуска",isOn:Binding(
                        get:{profile.rememberSession ?? false},set:{profile.rememberSession=$0}))
                    Text("Сессии сохраняются при переключении серверов. После выхода из приложения восстанавливаются только cookies с разрешённым сервером сроком действия. Код 2FA не сохраняется.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    SecureField("API Token",text:$secret)
                    Text("Токен хранится только в macOS Keychain. Для управления нужен scope admin; monitor подходит для мониторинга.").font(.caption).foregroundStyle(.secondary)
                }
                } else {
                    TextField("SSH-хост",text:$ssh.host)
                    TextField("SSH-порт",value:$ssh.port,format:.number.grouping(.never))
                    TextField("SSH-пользователь",text:$ssh.user)
                    HStack {
                        TextField("Приватный ключ (необязательно)",text:$ssh.identityPath)
                        Button("Выбрать…"){chooseKey()}
                    }
                    Text("Только чтение. Нужен SSH-ключ и подтверждённый ключ хоста в known_hosts. При необходимости один раз выполните ssh-add --apple-use-keychain в Терминале. Приватный ключ не копируется.").font(.caption).foregroundStyle(.secondary)
                }
            }.formStyle(.grouped)
            if let error=error { Text(error).foregroundStyle(.red).font(.caption) }
            HStack {
                Button("Отмена"){dismiss()}
                Spacer()
                if profile.isPanel {Button("Сохранить профиль") { saveOnly() }.disabled(!valid)}
                Button("Подключиться") {
                    if !profile.isPanel {saveOnly();return}
                    do {
                        let s=secret, o=otp
                        try prepare()
                        let p=profile
                        dismiss()
                        Task { await store.connect(p,secret:s,otp:o) }
                    } catch { self.error=error.localizedDescription }
                }.buttonStyle(.borderedProminent).disabled(!valid || (profile.isPanel && (secret.isEmpty || (profile.auth == .password && profile.username.isEmpty))))
            }
        }.padding(22).frame(width:520)
            .onAppear {
                if profile.isPanel {secret=Secrets.get(Secrets.key(profile)) ?? ""}
                else {ssh=store.sshConfiguration(profile) ?? SSHConfiguration(host:profile.address)}
            }
            .onChange(of:profile.address) {_ in secret=""}
            .onChange(of:profile.auth) {_ in secret="";otp=""}
            .onChange(of:profile.username) {_ in if profile.auth == .password {secret="";otp=""}}
    }
    var valid: Bool { !profile.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && (profile.isPanel ? !profile.address.isEmpty : ssh.valid) }
    func chooseKey() {
        let picker=NSOpenPanel()
        picker.canChooseFiles=true;picker.canChooseDirectories=false;picker.allowsMultipleSelection=false
        picker.directoryURL=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        picker.showsHiddenFiles=true
        if picker.runModal() == .OK,let url=picker.url {ssh.identityPath=url.path}
    }
    func prepare() throws {
        profile.address=try PanelURL.normalized(profile.address).absoluteString
        if let prior=store.profiles.first(where:{$0.id==profile.id}), !prior.sameLogin(as:profile) {
            Secrets.remove(Secrets.key(prior))
        }
    }
    func saveOnly() {
        do {
            if profile.isPanel {try prepare();try store.saveProfile(profile)}
            else {
                profile.address=ssh.host;profile.username="";profile.rememberSession=false;profile.rememberPassword=false
                try store.saveProfile(profile);try store.saveSSH(ssh,profile:profile)
            }
            store.select(profile.id,force:true);dismiss()
        }
        catch {self.error=error.localizedDescription}
    }
}
@MainActor struct SettingsPage: View {
    @EnvironmentObject var store: AppStore
    @AppStorage("appearance") var theme: AppTheme = .system
    var body: some View {
        Form {
            SwiftUI.Section("Внешний вид") {
                Picker("Тема",selection:$theme) {ForEach(AppTheme.allCases){Text($0.title).tag($0)}}
            }
            SwiftUI.Section("Подключение") {
                LabeledContent("Сервер",value:store.selected?.name ?? "—")
                LabeledContent("Обновление статистики",value:store.selected?.isPanel == false ? "Каждые 30 секунд":"Каждые 5 секунд")
                LabeledContent("Защита",value:store.selected?.isPanel == false ? "SSH · known_hosts · Keychain":"HTTPS · Keychain")
            }
            SwiftUI.Section("О приложении") {
                LabeledContent("3xuist",value:AppVersion.display)
                LabeledContent("Целевая версия 3x-ui",value:"3.12.0")
                Text("Нативный клиент 3x-ui и SSH-мониторинга Linux. VPN — дополнительный модуль.").foregroundStyle(.secondary).font(.caption)
            }
        }.formStyle(.grouped)
    }
}

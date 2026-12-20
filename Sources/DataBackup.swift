import SwiftUI
import AppKit
import UniformTypeIdentifiers

// Portable settings only. Secrets in Keychain, cookies and VPN URLs do not
// enter this unencrypted file. A new machine will request authorization.
private struct LocalBackup:Codable {
    let schema:Int
    let createdAt:Date
    let profiles:[ServerProfile]
    let appearance:String
    let pageSize:Int
    let releaseRepository:String
    var showInbounds:Bool? = nil
    var showExpiry:Bool? = nil
    var showLimits:Bool? = nil
}
@MainActor struct DataBackupView:View {
    @EnvironmentObject var store:AppStore
    @EnvironmentObject var vpn:VPNProfiles
    @AppStorage("appearance") private var theme:AppTheme = .system
    @AppStorage("clientsShowInbounds") private var showInbounds=true
    @AppStorage("clientsShowExpiry") private var showExpiry=true
    @AppStorage("clientsShowLimits") private var showLimits=true
    @State private var importPreview:LocalBackup?
    @State private var message:String?
    @State private var backupBusy=false
    private var preferencesFolder:URL {FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences")}
    private var preferencesURL:URL {preferencesFolder.appendingPathComponent("ru.koensu.3xuist.plist")}
    private var lastServerBackup:Date? {
        guard let id=store.selectedID else{return nil}
        return UserDefaults.standard.object(forKey:"lastDatabaseBackup."+id.uuidString) as? Date
    }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                Text("Данные и резервное копирование").font(.title2.weight(.semibold))
                VStack(alignment:.leading,spacing:11) {
                    Label("Локальные данные 3xuist",systemImage:"internaldrive").font(.headline)
                    LabeledContent("Профили серверов",value:String(store.profiles.count))
                    LabeledContent("VPN-профили",value:String(vpn.profiles.count))
                    LabeledContent("Настройки",value:"UserDefaults")
                    HStack {
                        Text(preferencesURL.path).font(.system(.caption,design:.monospaced)).textSelection(.enabled).foregroundStyle(.secondary)
                        Spacer()
                        Button("Показать в Finder"){
                            if FileManager.default.fileExists(atPath:preferencesURL.path) {NSWorkspace.shared.activateFileViewerSelecting([preferencesURL])}
                            else {NSWorkspace.shared.open(preferencesFolder)}
                        }
                    }
                    LabeledContent("Секреты",value:"macOS Keychain")
                    HStack {
                        Text("Пароли, токены, cookies и VPN-ссылки хранятся отдельно.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Открыть Связку ключей"){
                            if let url=NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.apple.keychainaccess"){NSWorkspace.shared.open(url)}
                            else {message="Откройте «Связку ключей» через Spotlight и найдите ru.koensu.3xuist."}
                        }
                    }
                }.panelCard()
                VStack(alignment:.leading,spacing:11) {
                    Label("Настройки приложения",systemImage:"doc.zipper").font(.headline)
                    Text("Экспортирует список серверов, тему, размер страницы, видимость колонок. Восстановление добавляет недостающие серверы, не заменяя текущие профили.").font(.callout).foregroundStyle(.secondary)
                    Text("Файл JSON содержит адреса серверов и логины панелей; храните его в безопасном месте. Пароли, API-токены, cookies, VPN-ссылки и локальные SSH-настройки не экспортируются.").font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button{exportSettings()}label:{Label("Экспорт настроек",systemImage:"square.and.arrow.up")}
                        Button{chooseImport()}label:{Label("Импорт настроек",systemImage:"square.and.arrow.down")}
                    }
                }.panelCard()
                VStack(alignment:.leading,spacing:11) {
                    Label("База панели 3x-ui",systemImage:"externaldrive.badge.timemachine").font(.headline)
                    if let p=store.selected,p.isPanel,store.connected {
                        LabeledContent("Сервер",value:p.name)
                        LabeledContent("Последняя копия",value:lastServerBackup?.formatted(date:.abbreviated,time:.shortened) ?? "Не создана")
                        Text("Скачивание полной базы (.db или .dump) без изменений на сервере. База может содержать конфиденциальную информацию и учётные данные клиентов.").font(.callout).foregroundStyle(.secondary)
                        HStack {
                            Button {Task{await downloadDatabase(profile:p)}} label:{Label("Создать резервную копию",systemImage:"arrow.down.doc")}
                                .buttonStyle(.borderedProminent).disabled(backupBusy || store.busy || store.serverOperationActive)
                            if backupBusy {ProgressView().controlSize(.small)}
                        }
                        Text("Восстановление серверной базы пока выполняется через веб-панель 3x-ui.").font(.caption).foregroundStyle(.secondary)
                    } else {Text(store.selected?.isPanel == false ? "Для SSH-профилей база 3x-ui не предусмотрена.":"Подключитесь к панели, чтобы создать резервную копию базы.").foregroundStyle(.secondary)}
                }.panelCard()
                if let message=message {
                    HStack{
                        Text(message).font(.callout).textSelection(.enabled)
                        Spacer()
                        Button{self.message=nil}label:{Image(systemName:"xmark.circle")}.buttonStyle(.borderless)
                    }.panelCard()
                }
            }.padding(20)
        }
        .alert("Импортировать настройки?",isPresented:Binding(get:{importPreview != nil},set:{if !$0{importPreview=nil}})) {
            Button("Отмена",role:.cancel){importPreview=nil}
            Button("Импортировать"){applyImport()}
        }message:{
            Text("Профилей в копии: "+String(importPreview?.profiles.count ?? 0)+". Существующие панели и их авторизация сохранятся; новые профили потребуют входа. Тема, размер страницы, колонки (если сохранены) будут восстановлены.")
        }
    }
    private func exportSettings() {
        do {
            // Profile identities are included as metadata only. Import does
            // not reuse IDs to avoid binding unrelated Keychain secrets.
            let payload=LocalBackup(schema:1,createdAt:Date(),profiles:store.profiles,appearance:theme.rawValue,pageSize:store.pageSize,releaseRepository:"goyongsu/3xuist",showInbounds:showInbounds,showExpiry:showExpiry,showLimits:showLimits)
            let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys];encoder.dateEncodingStrategy = .iso8601
            let data=try encoder.encode(payload)
            if let url=try save(data,name:"3xuist-settings-"+stamp()+".json",type:.json) {message="Настройки сохранены: "+url.lastPathComponent}
        }catch{message=error.localizedDescription}
    }
    private func chooseImport() {
        let picker=NSOpenPanel();picker.allowedContentTypes=[.json];picker.allowsMultipleSelection=false;picker.canChooseDirectories=false
        guard picker.runModal() == .OK,let url=picker.url else{return}
        do {
            let attrs=try FileManager.default.attributesOfItem(atPath:url.path)
            guard ((attrs[.size] as? NSNumber)?.intValue ?? Int.max) <= 5_000_000 else {throw AppError.message("Файл настроек слишком большой.")}
            let decoder=JSONDecoder();decoder.dateDecodingStrategy = .iso8601
            let payload=try decoder.decode(LocalBackup.self,from:Data(contentsOf:url))
            guard payload.schema==1,payload.profiles.count<=1000,AppTheme(rawValue:payload.appearance) != nil,
                  [15,25,50,100,150].contains(payload.pageSize) else {throw AppError.message("Неподдерживаемый формат резервной копии.")}
            for p in payload.profiles {
                try p.validateAddress()
                guard !p.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {throw AppError.message("В резервной копии есть профиль без имени.")}
            }
            importPreview=payload
        }catch{message="Не удалось прочитать копию: "+error.localizedDescription}
    }
    private func applyImport() {
        guard let payload=importPreview else{return}
        importPreview=nil
        do {
            var added=0
            for var p in payload.profiles {
                try p.validateAddress()
                if p.isPanel {p.address=try PanelURL.normalized(p.address).absoluteString}
                guard !store.profiles.contains(where:{$0.serverKind==p.serverKind && $0.bindingAddress==p.bindingAddress && (!p.isPanel || ($0.auth==p.auth && (p.auth == .token || $0.username==p.username)))}) else {continue}
                p.id=UUID();p.rememberPassword=false;p.rememberSession=false
                try store.saveProfile(p);added+=1
            }
            theme=AppTheme(rawValue:payload.appearance) ?? .system
            store.pageSize=payload.pageSize;store.page=1;store.renderClientPage()
            if let value=payload.showInbounds {showInbounds=value}
            if let value=payload.showExpiry {showExpiry=value}
            if let value=payload.showLimits {showLimits=value}
            message="Настройки восстановлены. Добавлено серверов: "+String(added)+". Существующие профили не изменены."
        }catch{message=error.localizedDescription}
    }
    private func downloadDatabase(profile:ServerProfile) async {
        guard store.selectedID==profile.id,let api=store.api,store.beginServerOperation(profile.id) else{return}
        backupBusy=true;defer{backupBusy=false;store.endServerOperation(profile.id)}
        do {
            let backup=try await api.backup()
            let safe=profile.name.replacingOccurrences(of:"[^A-Za-z0-9А-Яа-яЁё_-]",with:"_",options:.regularExpression)
            let name="3x-ui-"+safe+"-"+stamp()+"."+backup.fileExtension
            let type=UTType(filenameExtension:backup.fileExtension) ?? .data
            if let url=try save(backup.data,name:name,type:type) {
                UserDefaults.standard.set(Date(),forKey:"lastDatabaseBackup."+profile.id.uuidString)
                message="Копия базы сервера «"+profile.name+"» сохранена: "+url.lastPathComponent+" ("+bytes(Double(backup.data.count))+")."
            }
        }catch{message="Резервная копия не создана: "+error.localizedDescription}
    }
    private func stamp()->String {
        let f=DateFormatter();f.locale=Locale(identifier:"en_US_POSIX");f.dateFormat="yyyy-MM-dd_HH-mm-ss"
        return f.string(from:Date())
    }
    private func save(_ data:Data,name:String,type:UTType)throws->URL? {
        let panel=NSSavePanel();panel.nameFieldStringValue=name;panel.allowedContentTypes=[type];panel.canCreateDirectories=true
        guard panel.runModal() == .OK,let url=panel.url else{return nil}
        try data.write(to:url,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
        return url
    }
}

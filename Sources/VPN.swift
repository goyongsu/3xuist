import SwiftUI
import Foundation

// Optional connection profiles are completely independent of panel API credentials.
// Actual system tunnel requires an installed, signed Network Extension and an engine.
struct VPNProfile:Codable,Identifiable {
    var id=UUID()
    var name:String
    var scheme:String
}
@MainActor final class VPNProfiles:ObservableObject {
    @Published private(set) var profiles:[VPNProfile]=[]
    init(){if let d=UserDefaults.standard.data(forKey:"vpnProfiles"),let p=try? JSONDecoder().decode([VPNProfile].self,from:d){profiles=p}}
    func add(name:String,link:String)throws {
        let trimmed=link.trimmingCharacters(in:.whitespacesAndNewlines)
        let scheme=trimmed.components(separatedBy:"://").first?.lowercased() ?? ""
        guard ["vless","vmess","trojan","ss","hysteria","hysteria2","hy2","wireguard","tuic","https"].contains(scheme),trimmed.contains("://"),trimmed.count>scheme.count+3,!trimmed.contains("\n") else {throw AppError.message("Ожидается одна поддерживаемая ссылка конфигурации или HTTPS-подписки.")}
        let p=VPNProfile(name:name.isEmpty ? scheme.uppercased():name,scheme:scheme)
        try Secrets.store(trimmed,key:"vpn."+p.id.uuidString)
        profiles.append(p);persist()
    }
    func remove(_ p:VPNProfile){Secrets.remove("vpn."+p.id.uuidString);profiles.removeAll{$0.id==p.id};persist()}
    private func persist(){if let d=try? JSONEncoder().encode(profiles){UserDefaults.standard.set(d,forKey:"vpnProfiles")}}
}
@MainActor struct VPNView: View {
    @EnvironmentObject var vpn:VPNProfiles
    @State private var name=""
    @State private var link=""
    @State private var add=false
    @State private var error:String?
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                HStack {Text("VPN").font(.title2.weight(.semibold));Spacer();Button{add=true}label:{Label("Импорт",systemImage:"plus")}.buttonStyle(.borderedProminent)}
                HStack(alignment:.center,spacing:16) {
                    Image(systemName:"shield.lefthalf.filled").font(.system(size:36)).foregroundStyle(.secondary)
                    VStack(alignment:.leading,spacing:6) {
                        Text("Системный VPN не настроен").font(.headline)
                        Text("В этой версии можно сохранять профили. Подключение через Network Extension появится после интеграции и подписи туннельного движка. HTTPS-доступ к панели работает независимо.").font(.callout).foregroundStyle(.secondary)
                    }
                }.panelCard()
                Text("Мои профили").font(.headline)
                ForEach(vpn.profiles){p in HStack {
                    Image(systemName:"network").foregroundStyle(.secondary)
                    VStack(alignment:.leading,spacing:3){Text(p.name).font(.headline);Text(p.scheme.uppercased()).font(.caption).foregroundStyle(.secondary)}
                    Spacer()
                    Button(role:.destructive){vpn.remove(p)}label:{Image(systemName:"trash")}.buttonStyle(.borderless).help("Удалить локальный профиль")
                }.panelCard()}
                if vpn.profiles.isEmpty {Text("Импортируйте ссылку или выберите «В VPN» в карточке клиента подключённой панели.").foregroundStyle(.secondary).padding(.vertical,20)}
            }.padding(20)
        }.sheet(isPresented:$add) {
            VStack(alignment:.leading,spacing:14) {
                Text("Импорт VPN-профиля").font(.title2.weight(.semibold))
                TextField("Название",text:$name)
                SecureField("Ссылка конфигурации / подписки",text:$link)
                Text("Ссылка будет храниться в Keychain. Запрос к серверу при импорте не выполняется.").font(.caption).foregroundStyle(.secondary)
                if let error=error {Text(error).font(.caption).foregroundStyle(.red)}
                HStack{Spacer();Button("Отмена"){add=false;link="";error=nil}
                    Button("Сохранить"){do{try vpn.add(name:name,link:link);link="";name="";add=false;error=nil}catch{self.error=error.localizedDescription}}.buttonStyle(.borderedProminent).disabled(link.isEmpty)}
            }.padding(20).frame(width:460)
        }
    }
}

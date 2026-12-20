import Foundation
import SwiftUI

enum AuthMode: String, Codable, CaseIterable, Identifiable {
    case token, password
    var id: String { rawValue }
    var title: String { self == .token ? "API Token" : "Логин и пароль / 2FA" }
}
enum AppTheme: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { switch self { case .system: return "Системная"; case .light: return "Светлая"; case .dark: return "Тёмная" } }
    var colorScheme: ColorScheme? { self == .system ? nil : (self == .light ? .light : .dark) }
}
struct ServerProfile: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var address: String
    var username: String = ""
    var auth: AuthMode = .token
    var rememberPassword = false
    // Optional for backwards-compatible decoding of 0.1.0 profiles.
    var rememberSession: Bool? = nil
    // Nil decodes legacy profiles without changing their IDs or Keychain keys.
    var kind: ServerKind? = nil
    var serverKind: ServerKind { kind ?? .panel }
    var isPanel: Bool { serverKind == .panel }
    var baseURL: URL? { isPanel ? (try? PanelURL.normalized(address)) : nil }
    var bindingAddress: String? { isPanel ? baseURL?.absoluteString : "ssh:"+address }
    func validateAddress() throws {
        if isPanel { _ = try PanelURL.normalized(address) }
        else {
            guard SSHConfiguration(host:address,user:"monitor").valid else {
                throw AppError.message("Нужен корректный адрес Linux-сервера без протокола и порта.")
            }
        }
    }
    func sameLogin(as other: ServerProfile) -> Bool {
        id == other.id && serverKind == other.serverKind && bindingAddress == other.bindingAddress &&
        (!isPanel || (auth == other.auth && (auth == .token || username == other.username)))
    }
}
enum PanelURL {
    static func normalized(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let input = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard var c = URLComponents(string: input), c.scheme?.lowercased() == "https",
              let host = c.host, !host.isEmpty, c.user == nil, c.password == nil,
              c.query == nil, c.fragment == nil else { throw AppError.message("Нужен корректный HTTPS-адрес панели, без логина, пароля и параметров.") }
        c.scheme = "https"
        var path = c.percentEncodedPath
        while path.hasSuffix("/") && !path.isEmpty { path.removeLast() }
        for suffix in ["/panel/api/openapi.json", "/panel/inbounds", "/panel/clients", "/panel/settings", "/panel", "/login"] {
            if path.hasSuffix(suffix) { path.removeLast(suffix.count); break }
        }
        c.percentEncodedPath = path
        guard let url = c.url else { throw AppError.message("Некорректный адрес.") }
        return url
    }
    static func endpoint(_ base: URL, _ components: [String], query: [URLQueryItem] = []) throws -> URL {
        var c = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#%"))
        let safe = try components.map { part -> String in
            guard part != ".", part != "..", !part.isEmpty, let escaped = part.addingPercentEncoding(withAllowedCharacters: allowed) else { throw AppError.message("Некорректный путь запроса.") }
            return escaped
        }
        c.percentEncodedPath += "/" + safe.joined(separator: "/")
        c.queryItems = query.isEmpty ? nil : query
        guard let u = c.url else { throw AppError.message("Некорректный адрес запроса.") }
        return u
    }
}
enum AppError: LocalizedError {
    case message(String), unauthorized, http(Int), invalidResponse
    var errorDescription: String? {
        switch self {
        case .message(let s): return s
        case .unauthorized: return "Сессия истекла или недостаточно прав. Проверьте авторизацию."
        case .http(let code): return "Сервер вернул HTTP \(code). Проверьте адрес и права доступа."
        case .invalidResponse: return "Ответ не соответствует API 3x-ui. Проверьте адрес панели и версию."
        }
    }
}
// Flexible decoding deliberately tolerates the untyped objects in the supplied OpenAPI schema.
enum JSONValue: Codable, Hashable {
    case null, bool(Bool), integer(Int64), number(Double), string(String), array([JSONValue]), object([String:JSONValue])
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let x = try? c.decode(Bool.self) { self = .bool(x) }
        else if let x = try? c.decode(Int64.self) { self = .integer(x) }
        else if let x = try? c.decode(Double.self) { self = .number(x) }
        else if let x = try? c.decode(String.self) { self = .string(x) }
        else if let x = try? c.decode([JSONValue].self) { self = .array(x) }
        else { self = .object(try c.decode([String:JSONValue].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .integer(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }
    subscript(_ key: String) -> JSONValue { if case .object(let v) = self { return v[key] ?? .null }; return .null }
    var text: String { if case .string(let v) = self { return v }; return "" }
    var optionalNumber: Double? {
        switch self { case .integer(let v): return Double(v); case .number(let v): return v; case .string(let v): return Double(v); default: return nil }
    }
    var number: Double { optionalNumber ?? 0 }
    var int: Int { guard let n = optionalNumber, n.isFinite, n >= Double(Int.min), n < Double(Int.max) else { return 0 }; return Int(n) }
    var bool: Bool { if case .bool(let v) = self { return v }; return false }
    var array: [JSONValue] { if case .array(let v) = self { return v }; return [] }
    var pretty: String {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
    var notNull: Bool { if case .null = self { return false }; return true }
}
struct Envelope: Decodable { var success: Bool; var msg: String?; var obj: JSONValue? }
struct ClientRow: Identifiable {
    let raw: JSONValue
    var id: String { email }
    var email: String { raw["email"].text }
    var group: String { raw["group"].text }
    var comment: String { raw["comment"].text }
    var enabled: Bool { raw["enable"].bool }
    var trafficUp:Double? { raw["traffic"]["up"].optionalNumber }
    var trafficDown:Double? { raw["traffic"]["down"].optionalNumber }
    var trafficTotal:Double? {
        guard let up=trafficUp,let down=trafficDown,up.isFinite,down.isFinite,up>=0,down>=0,(up+down).isFinite else{return nil}
        return up+down
    }
    var used: Double { trafficTotal ?? 0 }
    var quotaExhausted:Bool {limit>0 && (trafficTotal.map{$0>=limit} ?? false)}
    var expiryDate:Date? {expiry.isFinite && expiry>0 ? Date(timeIntervalSince1970:expiry/1000):nil}
    var expired:Bool {expiryDate.map{$0<=Date()} ?? false}
    var limit: Double { raw["totalGB"].number }
    var expiry: Double { raw["expiryTime"].number }
    var inboundIDs: [Int] { raw["inboundIds"].array.map(\.int) }
}
struct InboundRow: Identifiable {
    let raw: JSONValue
    var id: Int { raw["id"].int }
    var title: String { raw["remark"].text.isEmpty ? raw["tag"].text : raw["remark"].text }
    var proto: String { raw["protocol"].text.uppercased() }
    var enabled: Bool { raw["enable"].bool }
    var used: Double { raw["up"].number + raw["down"].number }
    var port: Int { raw["port"].int }
}
enum Section: String, CaseIterable, Identifiable {
    case dashboard, clients, inbounds, groups, nodes, logs, xray, ssh, vpn, updates, data, settings
    var id: String { rawValue }
    var title: String { switch self {
    case .dashboard: return "Дашборд"; case .clients: return "Клиенты"; case .inbounds: return "Inbounds"
    case .groups: return "Группы"; case .nodes: return "Ноды"; case .logs: return "Логи"
    case .xray: return "Xray"; case .ssh: return "Сервер · SSH"; case .vpn: return "VPN"; case .updates: return "Обновления"; case .data: return "Данные и копии"; case .settings: return "Настройки"
    } }
    var symbol: String { switch self {
    case .dashboard: return "square.grid.2x2"; case .clients: return "person.2"; case .inbounds: return "arrow.left.arrow.right"
    case .groups: return "folder"; case .nodes: return "server.rack"; case .logs: return "doc.text"
    case .xray: return "cpu"; case .ssh: return "terminal"; case .vpn: return "shield.lefthalf.filled"; case .updates: return "arrow.down.circle"; case .data: return "externaldrive"; case .settings: return "gearshape"
    } }
}
func bytes(_ n: Double) -> String {
    guard n.isFinite, n >= 0, n < Double(Int64.max) else { return "—" }
    if n==0 {return "0 Б"}
    return ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .binary)
}
func percent(_ n: Double?) -> String { n.map { String(format: "%.1f%%", $0) } ?? "—" }
func ratio(_ item: JSONValue) -> Double? {
    guard let total = item["total"].optionalNumber, total > 0 else { return nil }
    if let used = item["current"].optionalNumber ?? item["used"].optionalNumber { return min(100, max(0, 100*used/total)) }
    return nil
}

// The overview endpoint returns a time series for each of these exact API keys.
enum DashboardMetric: String, CaseIterable, Identifiable, Hashable {
    case cpu, mem, swap, diskUsage, netUp, netDown, tcpCount, udpCount
    var id:String {rawValue}
    func snapshot(_ status:JSONValue)->Double? {
        switch self {
        case .cpu:return status["cpu"].optionalNumber
        case .mem:return ratio(status["mem"])
        case .swap:return ratio(status["swap"])
        case .diskUsage:return ratio(status["disk"])
        case .netUp:return status["netIO"]["up"].optionalNumber
        case .netDown:return status["netIO"]["down"].optionalNumber
        case .tcpCount:return status["tcpCount"].optionalNumber
        case .udpCount:return status["udpCount"].optionalNumber
        }
    }
}
enum DashboardRange: Int, CaseIterable, Identifiable, Hashable {
    case twoMinutes=2, fiveMinutes=5, thirtyMinutes=30, oneHour=60, threeHours=180, sixHours=360, twelveHours=720, oneDay=1440, twoDays=2880, sevenDays=10080
    var id:Int {rawValue}
    var duration:Double {Double(rawValue*60)}
    var label:String {
        switch self {
        case .twoMinutes:return "2 мин"
        case .fiveMinutes:return "5 мин"
        case .thirtyMinutes:return "30 мин"
        case .oneHour:return "1 час"
        case .threeHours:return "3 часа"
        case .sixHours:return "6 часов"
        case .twelveHours:return "12 часов"
        case .oneDay:return "24 часа"
        case .twoDays:return "2 дня"
        case .sevenDays:return "7 дней"
        }
    }
}

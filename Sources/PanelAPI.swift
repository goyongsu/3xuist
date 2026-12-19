import Foundation
final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
// Each server connection owns its cookie jar: no cross-profile session reuse.
@MainActor final class PanelAPI {
    let profile: ServerProfile
    private let base: URL
    private let session: URLSession
    private let cookieStorage: HTTPCookieStorage?
    private let token: String?
    private var csrf: String?
    init(profile: ServerProfile, token: String? = nil) throws {
        self.profile = profile; self.base = try PanelURL.normalized(profile.address); self.token = token
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 18
        config.timeoutIntervalForResource = 240
        config.httpShouldSetCookies = true
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.cookieStorage = config.httpCookieStorage
        self.session = URLSession(configuration: config, delegate: RejectRedirects(), delegateQueue: nil)
    }
    func close() { session.invalidateAndCancel() }
    // Never persist cookies that the server marks as session-only; explicit
    // expiration dates are preserved, not extended by recreating Max-Age.
    func persistCookies(for current: ServerProfile) throws {
        let key = Secrets.sessionKey(current.id)
        guard current.auth == .password, current.rememberSession == true,
              profile.sameLogin(as: current) else { Secrets.remove(key); return }
        let now = Date()
        let rows: [[String:Any]] = (cookieStorage?.cookies ?? []).compactMap { cookie in
            guard !cookie.isSessionOnly, let expires = cookie.expiresDate, expires > now,
                  let properties = cookie.properties else { return nil }
            var row = Dictionary(uniqueKeysWithValues:properties.map { ($0.key.rawValue, $0.value) })
            row.removeValue(forKey:HTTPCookiePropertyKey.maximumAge.rawValue)
            row[HTTPCookiePropertyKey.expires.rawValue] = expires
            guard PropertyListSerialization.propertyList(row, isValidFor:.binary) else { return nil }
            return row
        }
        guard !rows.isEmpty else { Secrets.remove(key); return }
        let data = try PropertyListSerialization.data(fromPropertyList:rows,format:.binary,options:0)
        try Secrets.store(data.base64EncodedString(),key:key)
    }
    func restoreCookies(_ encoded: String) -> Bool {
        guard token == nil, let storage = cookieStorage, let data = Data(base64Encoded:encoded),
              let plist = try? PropertyListSerialization.propertyList(from:data,options:[],format:nil),
              let rows = plist as? [[String:Any]] else { return false }
        var restored = false
        for row in rows {
            let properties = Dictionary(uniqueKeysWithValues:row.map { (HTTPCookiePropertyKey(rawValue:$0.key),$0.value) })
            guard let cookie = HTTPCookie(properties:properties), !cookie.isSessionOnly,
                  let expires = cookie.expiresDate, expires > Date() else { continue }
            storage.setCookie(cookie)
            restored = true
        }
        return restored
    }
    func renewCSRF() async throws {
        guard token == nil else { return }
        let value = try await get(["csrf-token"]).text
        guard !value.isEmpty else { throw AppError.invalidResponse }
        csrf = value
    }
    private func request(_ parts: [String], method: String = "GET", query: [URLQueryItem] = [], body: JSONValue? = nil, form: [URLQueryItem]? = nil) throws -> URLRequest {
        var request = URLRequest(url: try PanelURL.endpoint(base, parts, query: query))
        if parts.contains("installXray") || parts.contains("getDb") {request.timeoutInterval=180}
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("3xuist/1.0.0-beta", forHTTPHeaderField: "User-Agent")
        if let token = token { request.setValue("Bearer "+token, forHTTPHeaderField: "Authorization") }
        if let csrf = csrf, method != "GET" { request.setValue(csrf, forHTTPHeaderField: "X-CSRF-Token") }
        if let body = body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if let form = form {
            var c = URLComponents(); c.queryItems = form
            request.httpBody = Data((c.percentEncodedQuery ?? "").utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        return request
    }
    private func execute(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AppError.invalidResponse }
        if http.statusCode == 401 || http.statusCode == 403 { throw AppError.unauthorized }
        guard (200...299).contains(http.statusCode) else { throw AppError.http(http.statusCode) }
        return (data, http)
    }
    func get(_ parts: [String], query: [URLQueryItem] = []) async throws -> JSONValue {
        try await call(parts, query: query)
    }
    @discardableResult func call(_ parts: [String], method: String = "GET", query: [URLQueryItem] = [], body: JSONValue? = nil, form: [URLQueryItem]? = nil) async throws -> JSONValue {
        let (data, _) = try await execute(request(parts, method: method, query: query, body: body, form: form))
        guard let result = try? JSONDecoder().decode(Envelope.self, from: data) else { throw AppError.invalidResponse }
        guard result.success else { throw AppError.message(result.msg.flatMap { $0.isEmpty ? nil : $0 } ?? "Операция отклонена панелью.") }
        return result.obj ?? .null
    }
    func login(password: String, otp: String) async throws {
        csrf = try await get(["csrf-token"]).text
        guard let csrf = csrf, !csrf.isEmpty else { throw AppError.invalidResponse }
        var body: [String:JSONValue] = ["username":.string(profile.username), "password":.string(password)]
        if !otp.isEmpty { body["twoFactorCode"] = .string(otp) }
        try await call(["login"], method: "POST", body: .object(body))
        try await renewCSRF()
    }
    func status() async throws -> JSONValue { try await get(["panel","api","server","status"]) }
    func overviewHistory(bucket:Int) async throws -> JSONValue {
        try await get(["panel","api","server","overviewHistory",String(bucket)])
    }
    func clients(page: Int, size: Int, search: String, filter: String) async throws -> JSONValue {
        var q = [URLQueryItem(name:"page", value:String(page)), URLQueryItem(name:"pageSize", value:String(size))]
        if !search.isEmpty { q.append(.init(name:"search",value:search)) }
        if !filter.isEmpty { q.append(.init(name:"filter",value:filter)) }
        return try await get(["panel","api","clients","list","paged"], query:q)
    }
    func onlineClients() async throws -> Set<String> {
        let result = try await call(["panel","api","clients","onlines"],method:"POST")
        guard case .array(let rows) = result, rows.allSatisfy({ !$0.text.isEmpty }) else { throw AppError.invalidResponse }
        return Set(rows.map(\.text))
    }
    func lastOnline() async throws -> [String:Double] {
        let result=try await call(["panel","api","clients","lastOnline"],method:"POST")
        guard case .object(let values)=result else {throw AppError.invalidResponse}
        return values.compactMapValues { value in
            guard let n=value.optionalNumber,n.isFinite,n>=0 else {return nil}
            return n
        }
    }
    func inbounds() async throws -> [InboundRow] { try await get(["panel","api","inbounds","list"]).array.map { InboundRow(raw:$0) } }
    func backup() async throws -> (data:Data, fileExtension:String) {
        let (data,_) = try await execute(request(["panel","api","server","getDb"]))
        if data.starts(with:Data("SQLite format 3\0".utf8)) {return (data,"db")}
        if data.starts(with:Data("PGDMP".utf8)) {return (data,"dump")}
        throw AppError.message("Ответ не является поддерживаемой резервной копией SQLite или PostgreSQL.")
    }
}

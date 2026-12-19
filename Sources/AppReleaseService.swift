import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Strict semantic versions; never compare tags as strings or offer a downgrade.
struct AppReleaseVersion: Comparable, Equatable, Sendable {
    let major: Int
    let minor: Int
    let patch: Int
    let pre: [String]
    var core: String { "\(major).\(minor).\(patch)" }
    var isPrerelease: Bool { !pre.isEmpty }

    init?(_ raw: String) {
        let tag = raw.hasPrefix("v") ? String(raw.dropFirst()) : raw
        let build = tag.split(separator: "+", omittingEmptySubsequences: false)
        guard build.count <= 2, let first = build.first, !first.isEmpty,
              build.count == 1 || Self.validIdentifiers(String(build[1]), numericLeadingZero: true) else { return nil }
        let parts = first.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let numbers = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        guard numbers.count == 3,
              let major = Self.number(String(numbers[0])),
              let minor = Self.number(String(numbers[1])),
              let patch = Self.number(String(numbers[2])) else { return nil }
        self.major = major; self.minor = minor; self.patch = patch
        if parts.count == 2 {
            let suffix = String(parts[1])
            guard Self.validIdentifiers(suffix, numericLeadingZero: false) else { return nil }
            pre = suffix.components(separatedBy: ".")
        } else { pre = [] }
    }
    private static func digits(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.allSatisfy { (48...57).contains($0) }
    }
    private static func number(_ s: String) -> Int? {
        guard digits(s), s.count == 1 || s.first != "0" else { return nil }
        return Int(s)
    }
    private static func validIdentifiers(_ s: String, numericLeadingZero: Bool) -> Bool {
        s.components(separatedBy: ".").allSatisfy { item in
            !item.isEmpty && item.utf8.allSatisfy { b in
                (48...57).contains(b) || (65...90).contains(b) || (97...122).contains(b) || b == 45
            } && (numericLeadingZero || !digits(item) || item.count == 1 || item.first != "0")
        }
    }
    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        if lhs.pre.isEmpty != rhs.pre.isEmpty { return !lhs.pre.isEmpty }
        for (a, b) in zip(lhs.pre, rhs.pre) where a != b {
            let an = digits(a), bn = digits(b)
            if an && bn { return a.count == b.count ? a < b : a.count < b.count }
            if an != bn { return an }
            return a < b
        }
        return lhs.pre.count < rhs.pre.count
    }
}

enum AppReleaseAssetKind: String, Codable, CaseIterable, Sendable {
    case source, universal
    var title: String { self == .source ? "Архив исходников" : "Универсальная сборка (Apple Silicon / Intel)" }
}

struct AppReleaseAsset: Codable, Identifiable, Sendable {
    let id: Int
    let name: String
    let size: Int64
    let browser_download_url: URL
    let digest: String?
    let state: String?

    /// GitHub's published digest is an integrity check, not an independent publisher signature.
    var expectedSHA256: String? {
        guard let digest, digest.hasPrefix("sha256:") else { return nil }
        let hash = String(digest.dropFirst(7)).lowercased()
        guard hash.utf8.count == 64, hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return hash
    }
    var digestIsValid: Bool { digest == nil || expectedSHA256 != nil }
    func isOfficial(for tag: String) -> Bool {
        let url = browser_download_url
        guard size > 0, size <= AppReleaseService.maxAssetSize,
              state == nil || state == "uploaded",
              digestIsValid,
              url.scheme == "https", url.host?.lowercased() == "github.com",
              url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil,
              name.utf8.count <= 160, !name.contains("/"), !name.contains("\\"),
              name.hasSuffix(".zip") else { return false }
        let expected = ["goyongsu", "3xuist", "releases", "download", tag, name]
        return url.pathComponents.dropFirst().map { $0 } == expected
    }
}

struct AppRelease: Codable, Identifiable, Sendable {
    let id: Int
    let tag_name: String
    let name: String?
    let body: String?
    let published_at: Date?
    let draft: Bool
    let prerelease: Bool
    let assets: [AppReleaseAsset]

    var version: AppReleaseVersion? {
        guard let parsed = AppReleaseVersion(tag_name) else { return nil }
        // Some maintainers mark v1.2.3 as a pre-release without a suffix.
        return prerelease && !parsed.isPrerelease ? AppReleaseVersion(parsed.core + "-alpha") : parsed
    }
    var isPrerelease: Bool { prerelease || version?.isPrerelease == true }
    var title: String { name.flatMap { $0.isEmpty ? nil : $0 } ?? tag_name }
    var notes: String {
        let trimmed = (body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Описание изменений отсутствует." : String(trimmed.prefix(24_000))
    }
    var page: URL { AppReleaseService.releasesPage.appendingPathComponent("tag").appendingPathComponent(tag_name) }

    func asset(_ kind: AppReleaseAssetKind) -> AppReleaseAsset? {
        guard let version else { return nil }
        let shortTag = tag_name.hasPrefix("v") ? String(tag_name.dropFirst()) : tag_name
        let preferred: [String]
        switch kind {
        case .source:
            preferred = ["3xuist-\(shortTag)-source.zip",
                         "3xuist-\(shortTag)-github.zip"]
        case .universal:
            preferred = ["3xuist-\(shortTag)-macOS-universal.zip",
                         "3xuist-\(version.core)-macOS-universal.zip"]
        }
        for filename in preferred {
            if let match = assets.first(where: { $0.name == filename && $0.isOfficial(for: tag_name) }) { return match }
        }
        return nil
    }
}

enum AppReleaseServiceError: LocalizedError {
    case invalidResponse, rateLimited, status(Int), tooLarge, invalidAsset, wrongSize, wrongDigest, quarantineFailed, destination
    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "GitHub вернул неожиданный ответ."
        case .rateLimited: return "Достигнут лимит запросов GitHub. Повторите проверку позже."
        case .status(let status): return "GitHub ответил HTTP \(status)."
        case .tooLarge: return "Размер ответа или архива превышает допустимый предел."
        case .invalidAsset: return "Адрес или метаданные архива не соответствуют официальному релизу."
        case .wrongSize: return "Размер скачанного архива не совпал с размером в релизе."
        case .wrongDigest: return "Контрольная сумма SHA-256 не совпала. Архив отклонён."
        case .quarantineFailed: return "Не удалось сохранить отметку безопасности macOS. Архив не сохранён."
        case .destination: return "Не удалось безопасно сохранить архив в выбранной папке."
        }
    }
}

struct AppReleaseService: Sendable {
    static let releasesPage = URL(string: "https://github.com/goyongsu/3xuist/releases")!
    static let guidePage = URL(string: "https://github.com/goyongsu/3xuist/blob/main/Documentation/RELEASE-GUIDE.ru.md")!
    static let endpoint = URL(string: "https://api.github.com/repos/goyongsu/3xuist/releases?per_page=100")!
    static let maxAssetSize: Int64 = 512 * 1024 * 1024
    static let maxResponseSize = 12 * 1024 * 1024

    static func decode(_ data: Data) throws -> [AppRelease] {
        guard data.count <= maxResponseSize else { throw AppReleaseServiceError.tooLarge }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([AppRelease].self, from: data)
            .filter { !$0.draft && $0.version != nil && $0.published_at != nil }
            .sorted { a, b in
                guard let av = a.version, let bv = b.version else { return false }
                if av != bv { return av > bv }
                return (a.published_at ?? .distantPast) > (b.published_at ?? .distantPast)
            }
    }
    static func latest(_ releases: [AppRelease], current: AppReleaseVersion, includePrereleases: Bool) -> AppRelease? {
        releases.filter { !$0.draft && $0.published_at != nil && (includePrereleases || !$0.isPrerelease) }
            .filter { ($0.version ?? current) > current }
            .max { a, b in
                guard let av = a.version, let bv = b.version else { return false }
                if av != bv { return av < bv }
                return (a.published_at ?? .distantPast) < (b.published_at ?? .distantPast)
            }
    }
    func releases() async throws -> [AppRelease] {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 35
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config, delegate: AppUpdateRedirectPolicy(apiOnly: true), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: Self.endpoint)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("3xuist", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse,
              http.url?.host?.lowercased() == "api.github.com" else { throw AppReleaseServiceError.invalidResponse }
        if http.statusCode == 429 || (http.statusCode == 403 && http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0") {
            throw AppReleaseServiceError.rateLimited
        }
        guard http.statusCode == 200 else { throw AppReleaseServiceError.status(http.statusCode) }
        return try Self.decode(data)
    }

    /// The release download can redirect to GitHub's asset CDN, never arbitrary URLs.
    static func permitsRedirect(_ url: URL, apiOnly: Bool) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
              let host = url.host?.lowercased() else { return false }
        if apiOnly { return host == "api.github.com" && url.path == endpoint.path }
        if host == "github.com" { return url.path.hasPrefix("/goyongsu/3xuist/releases/download/") }
        return ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com",
                "github-releases.githubusercontent.com"].contains(host)
    }
}

class AppUpdateRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let apiOnly: Bool
    init(apiOnly: Bool) { self.apiOnly = apiOnly }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map { AppReleaseService.permitsRedirect($0, apiOnly: apiOnly) } == true ? request : nil)
    }
}

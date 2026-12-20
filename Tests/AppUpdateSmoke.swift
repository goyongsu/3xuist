import Foundation
import CryptoKit

@main
struct AppUpdateSmoke {
    static func main() throws {
        func version(_ text: String) -> AppReleaseVersion { AppReleaseVersion(text)! }
        precondition(version("v0.1.10-alpha") > version("v0.1.2"))
        precondition(version("0.1.1-alpha.11") > version("0.1.1-alpha.2"))
        precondition(version("0.1.1") > version("0.1.1-alpha"))
        precondition(version("0.1.1+build.2") == version("0.1.1"))
        for bad in ["", "v", "1.2", "1.02.3", "1.2.3-alpha.01", "1.2.3+", "1.2.3--?"] {
            precondition(AppReleaseVersion(bad) == nil, bad)
        }
        let date = Date()
        func release(_ id: Int, _ tag: String, prerelease: Bool = false, draft: Bool = false, assets: [AppReleaseAsset] = []) -> AppRelease {
            AppRelease(id: id, tag_name: tag, name: nil, body: "Notes", published_at: date,
                       draft: draft, prerelease: prerelease, assets: assets)
        }
        let archive = "3xuist-0.1.4-alpha-source.zip"
        let official = URL(string: "https://github.com/goyongsu/3xuist/releases/download/v0.1.4-alpha/\(archive)")!
        let asset = AppReleaseAsset(id: 1, name: archive, size: 12, browser_download_url: official, digest: nil, state: "uploaded")
        let foreign = AppReleaseAsset(id: 2, name: archive, size: 12, browser_download_url: URL(string: "https://example.com/\(archive)")!, digest: nil, state: "uploaded")
        let badDigest = AppReleaseAsset(id: 3, name: archive, size: 12, browser_download_url: official, digest: "sha256:wrong", state: "uploaded")
        let alpha = release(1, "v0.1.4-alpha", prerelease: true, assets: [foreign, badDigest, asset])
        let stable = release(2, "v0.1.3")
        let all = [alpha, stable, release(3, "v99.0.0", draft: true), release(4, "v0.1.0"), release(5, "invalid")]
        precondition(AppReleaseService.latest(all, current: version("0.1.3-alpha"), includePrereleases: true)?.id == 1)
        precondition(AppReleaseService.latest(all, current: version("0.1.3-alpha"), includePrereleases: false)?.id == 2)
        precondition(AppReleaseService.latest(all, current: version("0.1.4"), includePrereleases: true) == nil)
        precondition(alpha.asset(.source)?.id == 1 && alpha.asset(.universal) == nil)
        precondition(version("0.1.4-beta") > version("0.1.4-alpha"))
        precondition(version("0.1.4-rc.2") > version("0.1.4-beta.2"))
        precondition(release(90, "v0.1.4", prerelease: true).version == version("0.1.4-alpha"))
        precondition(AppReleaseService.latest([], current: version("0.1.4-alpha"), includePrereleases: true) == nil)
        precondition(AppReleaseService.permitsRedirect(URL(string: "https://release-assets.githubusercontent.com/download")!, apiOnly: false))
        precondition(!AppReleaseService.permitsRedirect(URL(string: "https://github.com/other/project/releases/download/v1.0.0/a.zip")!, apiOnly: false))
        precondition(!AppReleaseService.permitsRedirect(URL(string: "https://example.com/archive.zip")!, apiOnly: false))
        precondition(!AppReleaseService.permitsRedirect(URL(string: "http://api.github.com/repos/goyongsu/3xuist/releases")!, apiOnly: true))
        // The release asset names expected for 0.1.4 (fixture).
        let universalName = "3xuist-0.1.4-alpha-macOS-universal.zip"
        let universalURL = URL(string: "https://github.com/goyongsu/3xuist/releases/download/v0.1.4-alpha/\(universalName)")!
        let universal = AppReleaseAsset(id: 4, name: universalName, size: 1024, browser_download_url: universalURL,
                                        digest: "sha256:" + String(repeating: "a", count: 64), state: "uploaded")
        let published = release(6, "v0.1.4-alpha", prerelease: true, assets: [asset, universal])
        let oldInstall = AppReleaseService.latest([published], current: version("0.1.3-alpha"), includePrereleases: true)
        precondition(oldInstall?.asset(.source)?.name == archive)
        precondition(oldInstall?.asset(.universal)?.name == universalName)
        precondition(oldInstall?.asset(.universal)?.expectedSHA256 == String(repeating: "a", count: 64))
        precondition(AppReleaseService.latest([published], current: version("0.1.3-alpha"), includePrereleases: false) == nil)
        precondition(AppReleaseService.latest([published], current: version("0.1.4-alpha"), includePrereleases: true) == nil)
        // Major 1 beta must be offered to alpha installations that accept
        // prereleases, not to users who opted out; no same-version update.
        let betaName = "3xuist-1.0.0-beta-source.zip"
        let betaBinaryName = "3xuist-1.0.0-beta-macOS-universal.zip"
        let betaSource = AppReleaseAsset(id: 20, name: betaName, size: 12,
            browser_download_url: URL(string: "https://github.com/goyongsu/3xuist/releases/download/v1.0.0-beta/" + betaName)!,
            digest: nil, state: "uploaded")
        let betaBinary = AppReleaseAsset(id: 21, name: betaBinaryName, size: 1024,
            browser_download_url: URL(string: "https://github.com/goyongsu/3xuist/releases/download/v1.0.0-beta/" + betaBinaryName)!,
            digest: nil, state: "uploaded")
        let beta = release(22, "v1.0.0-beta", prerelease: true, assets: [betaSource,betaBinary])
        let betaUpdate = AppReleaseService.latest([published,beta], current: version("0.1.5-alpha"), includePrereleases: true)
        precondition(betaUpdate?.id == 22 && betaUpdate?.asset(.source)?.name == betaName && betaUpdate?.asset(.universal)?.name == betaBinaryName)
        precondition(AppReleaseService.latest([published,beta], current: version("0.1.5-alpha"), includePrereleases: false) == nil)
        precondition(AppReleaseService.latest([published,beta], current: version("1.0.0-beta"), includePrereleases: true) == nil)
        let betaPatch = release(23, "v1.0.1-beta", prerelease: true)
        precondition(AppReleaseService.latest([beta,betaPatch], current: version("1.0.0-beta"), includePrereleases: true)?.id == 23)
        precondition(AppReleaseService.latest([beta,betaPatch], current: version("1.0.1-beta"), includePrereleases: true) == nil)

        let minor = release(24, "v1.1.0-beta", prerelease: true)
        precondition(AppReleaseService.latest([betaPatch,minor], current: version("1.0.1-beta"), includePrereleases: true)?.id == 24)
        precondition(AppReleaseService.latest([betaPatch,minor], current: version("1.1.0-beta"), includePrereleases: true) == nil)

        precondition(!foreign.isOfficial(for: alpha.tag_name) && !badDigest.isOfficial(for: alpha.tag_name))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoded = try AppReleaseService.decode(encoder.encode(all))
        precondition(decoded.map(\.id) == [1, 2, 4])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("fixture.zip")
        let bytes = Data([0x50, 0x4b, 0x03, 0x04, 1, 2, 3, 4])
        try bytes.write(to: file)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        try AppUpdateDownload.verifyArchive(at: file, expected: digest)
        do {
            try AppUpdateDownload.verifyArchive(at: file, expected: String(repeating: "0", count: 64))
            fatalError("Mismatching digest was accepted")
        } catch AppReleaseServiceError.wrongDigest {}
        print("PASS: semver, prerelease filtering, draft exclusion, archive allowlist, SHA-256")
    }
}

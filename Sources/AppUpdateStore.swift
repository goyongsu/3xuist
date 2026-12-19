import SwiftUI
import AppKit

struct AppDownloadRecord: Codable, Identifiable {
    let id: UUID
    let tag: String
    let kind: AppReleaseAssetKind
    let filename: String
    let date: Date
    let path: String?
    let outcome: String
    let checkedSHA256: Bool
    var fileURL: URL? {
        guard let path, FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }
}

@MainActor
final class AppUpdateStore: ObservableObject {
    @Published var presented = false
    @Published private(set) var releases: [AppRelease] = []
    @Published private(set) var checking = false
    @Published private(set) var lastCheck: Date?
    @Published private(set) var lastAttempt: Date?
    @Published private(set) var checkError: String?
    @Published private(set) var downloadMessage: String?
    @Published private(set) var progress: AppDownloadProgress?
    @Published private(set) var downloading = false
    @Published private(set) var cancelling = false
    @Published private(set) var activeAssetName: String?
    @Published private(set) var history: [AppDownloadRecord] = []
    @Published private(set) var skippedTag: String?
    @Published var includePrereleases: Bool { didSet { defaults.set(includePrereleases, forKey: key("includePrereleases")) } }
    @Published var autoCheck: Bool { didSet { defaults.set(autoCheck, forKey: key("automatic")) } }
    private let defaults: UserDefaults
    private var downloadOperation: AppUpdateDownload?
    private var activeID: UUID?

    let installedVersion: String
    let current: AppReleaseVersion?
    private let prefix = "applicationUpdates."
    private func key(_ suffix: String) -> String { prefix + suffix }

    init(defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        self.defaults = defaults
        let installed = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        installedVersion = installed
        let channel = AppVersion.releaseChannel
        let semver = AppReleaseVersion(installed)
        current = !channel.isEmpty && semver?.isPrerelease == false ? AppReleaseVersion(installed + "-" + channel) : semver
        includePrereleases = defaults.object(forKey: "applicationUpdates.includePrereleases") == nil ? !channel.isEmpty : defaults.bool(forKey: "applicationUpdates.includePrereleases")
        autoCheck = defaults.object(forKey: "applicationUpdates.automatic") == nil ? true : defaults.bool(forKey: "applicationUpdates.automatic")
        lastCheck = defaults.object(forKey: "applicationUpdates.lastCheck") as? Date
        lastAttempt = defaults.object(forKey: "applicationUpdates.lastAttempt") as? Date
        skippedTag = defaults.string(forKey: "applicationUpdates.skippedTag")
        if let data = defaults.data(forKey: "applicationUpdates.history"), data.count < 2 * 1024 * 1024,
           let saved = try? JSONDecoder().decode([AppDownloadRecord].self, from: data) {
            history = Array(saved.prefix(40))
        }
        if let data = defaults.data(forKey: "applicationUpdates.releases"), data.count <= AppReleaseService.maxResponseSize,
           let saved = try? JSONDecoder().decode([AppRelease].self, from: data) {
            releases = saved.filter { !$0.draft && $0.published_at != nil && $0.version != nil }
        }
        checkError = defaults.string(forKey: "applicationUpdates.lastError")
    }

    var visibleReleases: [AppRelease] {
        releases.filter { includePrereleases || !$0.isPrerelease }
    }
    var available: AppRelease? {
        guard let current else { return nil }
        return AppReleaseService.latest(releases, current: current, includePrereleases: includePrereleases)
    }
    var hasNewUpdate: Bool {
        guard let available else { return false }
        return available.tag_name != skippedTag
    }
    var installedLabel: String { current?.isPrerelease == true ? (current?.core ?? installedVersion) + "-" + (current?.pre.joined(separator: ".") ?? "") : installedVersion }

    func show() {
        presented = true
        if !checking && (lastCheck == nil || checkError != nil) { Task { await check(force: true) } }
    }

    func automaticChecks() async {
        while !Task.isCancelled {
            await check()
            do { try await Task.sleep(nanoseconds: 3_600_000_000_000) } catch { return }
        }
    }

    func check(force: Bool = false) async {
        guard !checking else { return }
        if !force {
            guard autoCheck else { return }
            if let lastAttempt, Date().timeIntervalSince(lastAttempt) < 24 * 60 * 60 { return }
        }
        checking = true; checkError = nil
        lastAttempt = Date()
        defaults.set(lastAttempt, forKey: key("lastAttempt"))
        defer { checking = false }
        do {
            releases = try await AppReleaseService().releases()
            lastCheck = Date()
            defaults.set(lastCheck, forKey: key("lastCheck"))
            defaults.removeObject(forKey: key("lastError"))
            if let data = try? JSONEncoder().encode(releases), data.count <= AppReleaseService.maxResponseSize {
                defaults.set(data, forKey: key("releases"))
            }
        } catch is CancellationError {
            // An interrupted session is not claimed to be a successful check.
        } catch {
            checkError = error.localizedDescription
            defaults.set(checkError, forKey: key("lastError"))
        }
    }

    func skip(_ release: AppRelease) {
        skippedTag = release.tag_name
        defaults.set(skippedTag, forKey: key("skippedTag"))
    }
    func unskip() {
        skippedTag = nil
        defaults.removeObject(forKey: key("skippedTag"))
    }

    func requestDownload(_ kind: AppReleaseAssetKind, release: AppRelease) {
        guard !downloading, let asset = release.asset(kind), asset.isOfficial(for: release.tag_name) else { return }
        let panel = NSOpenPanel()
        panel.title = "Куда сохранить архив?"
        panel.prompt = "Скачать сюда"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        // Keep the modal download-folder picker attached to the appropriate window.
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in self?.beginDownload(kind, release: release, asset: asset, directory: url) }
        }
    }

    private func beginDownload(_ kind: AppReleaseAssetKind, release: AppRelease, asset: AppReleaseAsset, directory: URL) {
        guard !downloading, asset.isOfficial(for: release.tag_name) else { return }
        let token = UUID()
        activeID = token; downloading = true; cancelling = false
        activeAssetName = asset.name
        downloadMessage = "Загрузка архива…"
        progress = .init(received: 0, total: asset.size, bytesPerSecond: 0, verifying: false)
        let operation = AppUpdateDownload(asset: asset, directory: directory, progress: { [weak self] update in
            Task { @MainActor in
                guard let self, self.activeID == token, !self.cancelling else { return }
                self.progress = update
                self.downloadMessage = update.verifying ? "Проверка целостности архива…" : "Загрузка архива…"
            }
        }, completion: { [weak self] result in
            Task { @MainActor in self?.finishDownload(token: token, result: result, release: release, kind: kind, asset: asset) }
        })
        downloadOperation = operation
        operation.start()
    }

    private func finishDownload(token: UUID, result: Result<URL, Error>, release: AppRelease,
                                kind: AppReleaseAssetKind, asset: AppReleaseAsset) {
        guard activeID == token else { return }
        let record: AppDownloadRecord
        switch result {
        case .success(let url):
            let verified = asset.expectedSHA256 != nil
            downloadMessage = verified ? "Архив скачан; SHA-256 совпала. Установка не запускалась." :
                "Архив скачан; контрольная сумма не опубликована. Установка не запускалась."
            record = .init(id: token, tag: release.tag_name, kind: kind, filename: url.lastPathComponent,
                           date: Date(), path: url.path, outcome: "Скачан", checkedSHA256: verified)
        case .failure(let error):
            let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
            let status = cancelled ? "Отменено" : "Ошибка: \(error.localizedDescription)"
            downloadMessage = status
            record = .init(id: token, tag: release.tag_name, kind: kind, filename: asset.name,
                           date: Date(), path: nil, outcome: status, checkedSHA256: false)
        }
        history.insert(record, at: 0)
        history = Array(history.prefix(40))
        if let data = try? JSONEncoder().encode(history) { defaults.set(data, forKey: key("history")) }
        activeID = nil; downloadOperation = nil; downloading = false; cancelling = false; progress = nil
    }

    func cancelDownload() {
        guard downloading, !cancelling else { return }
        cancelling = true
        downloadMessage = "Отмена загрузки…"
        downloadOperation?.cancel()
    }

    func reveal(_ record: AppDownloadRecord) {
        if let url = record.fileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}

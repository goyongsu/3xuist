import Foundation
import CryptoKit
import CoreServices

struct AppDownloadProgress: Sendable {
    let received: Int64
    let total: Int64
    let bytesPerSecond: Double
    let verifying: Bool
    var fraction: Double { total > 0 ? min(1, max(0, Double(received) / Double(total))) : 0 }
}

/// A download never unzips, runs, installs, replaces an app, or removes quarantine.
final class AppUpdateDownload: AppUpdateRedirectPolicy, URLSessionDownloadDelegate, @unchecked Sendable {
    private let asset: AppReleaseAsset
    private let directory: URL
    private let progress: (AppDownloadProgress) -> Void
    private let completion: (Result<URL, Error>) -> Void
    private let lock = NSLock()
    private var cancelled = false
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    // The following fields are accessed only on the serial session delegate queue.
    private var outcome: Result<URL, Error>?
    private var startTime = Date()
    private var lastProgress = Date.distantPast

    init(asset: AppReleaseAsset, directory: URL, progress: @escaping (AppDownloadProgress) -> Void,
         completion: @escaping (Result<URL, Error>) -> Void) {
        self.asset = asset; self.directory = directory
        self.progress = progress; self.completion = completion
        super.init(apiOnly: false)
    }

    /// Called by the main-actor store once; callbacks occur on the delegate queue.
    func start() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 900
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let s = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        var request = URLRequest(url: asset.browser_download_url)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.setValue("3xuist", forHTTPHeaderField: "User-Agent")
        let t = s.downloadTask(with: request)
        lock.lock()
        session = s; task = t
        let wasCancelled = cancelled
        lock.unlock()
        if wasCancelled { t.cancel() } else { t.resume() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let t = task
        lock.unlock()
        t?.cancel()
    }
    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }; return cancelled
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > asset.size || totalBytesWritten > AppReleaseService.maxAssetSize {
            outcome = .failure(AppReleaseServiceError.wrongSize)
            downloadTask.cancel()
            return
        }
        let now = Date()
        if now.timeIntervalSince(lastProgress) >= 0.15 {
            lastProgress = now
            progress(.init(received: totalBytesWritten, total: asset.size,
                           bytesPerSecond: Double(totalBytesWritten) / max(0.1, now.timeIntervalSince(startTime)),
                           verifying: false))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        do {
            if isCancelled { throw CancellationError() }
            guard let http = downloadTask.response as? HTTPURLResponse,
                  let finalURL = http.url,
                  AppReleaseService.permitsRedirect(finalURL, apiOnly: false) else {
                throw AppReleaseServiceError.invalidResponse
            }
            guard http.statusCode == 200 else { throw AppReleaseServiceError.status(http.statusCode) }
            let values = try location.resourceValues(forKeys: [.fileSizeKey])
            guard Int64(values.fileSize ?? -1) == asset.size else { throw AppReleaseServiceError.wrongSize }
            progress(.init(received: asset.size, total: asset.size, bytesPerSecond: 0, verifying: true))
            try Self.verifyArchive(at: location, expected: asset.expectedSHA256) {
                if self.isCancelled { throw CancellationError() }
            }
            if isCancelled { throw CancellationError() }
            let resultURL = try Self.saveWithoutOverwriting(location, directory: directory, asset: asset)
            if isCancelled {
                // A successfully moved file belongs to this task; no pre-existing file is removed.
                try? FileManager.default.removeItem(at: resultURL)
                throw CancellationError()
            }
            outcome = .success(resultURL)
        } catch { outcome = .failure(error) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let result = outcome ?? .failure(error ?? AppReleaseServiceError.invalidResponse)
        completion(result)
        session.finishTasksAndInvalidate()
        lock.lock(); self.task = nil; self.session = nil; lock.unlock()
    }

    static func verifyArchive(at url: URL, expected: String?, cancellation: () throws -> Void = {}) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var sha = SHA256()
        let prefix = try handle.read(upToCount: 4) ?? Data()
        guard prefix == Data([0x50, 0x4B, 0x03, 0x04]) else { throw AppReleaseServiceError.invalidAsset }
        sha.update(data: prefix)
        while true {
            try cancellation()
            guard let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty else { break }
            sha.update(data: data)
        }
        let actual = sha.finalize().map { String(format: "%02x", $0) }.joined()
        if let expected, actual != expected { throw AppReleaseServiceError.wrongDigest }
    }

    private static func saveWithoutOverwriting(_ temp: URL, directory: URL, asset: AppReleaseAsset) throws -> URL {
        let fm = FileManager.default
        let stem = String(asset.name.dropLast(4))
        for index in 0..<1000 {
            let name = index == 0 ? asset.name : "\(stem) (\(index + 1)).zip"
            var candidate = directory.appendingPathComponent(name, isDirectory: false)
            if fm.fileExists(atPath: candidate.path) { continue }
            do { try fm.moveItem(at: temp, to: candidate) }
            catch {
                if fm.fileExists(atPath: candidate.path) { continue }
                throw AppReleaseServiceError.destination
            }
            // URLSession is not a browser. Explicitly apply macOS download provenance;
            // preserve any quarantine properties already present on the downloaded file.
            do {
                let current = try candidate.resourceValues(forKeys: [.quarantinePropertiesKey])
                var properties = current.quarantineProperties ?? [:]
                properties[kLSQuarantineTypeKey as String] = kLSQuarantineTypeOtherDownload as String
                properties[kLSQuarantineAgentNameKey as String] = "3xuist"
                properties[kLSQuarantineDataURLKey as String] = asset.browser_download_url.absoluteString
                properties[kLSQuarantineOriginURLKey as String] = AppReleaseService.releasesPage.absoluteString
                var values = URLResourceValues()
                values.quarantineProperties = properties
                try candidate.setResourceValues(values)
                let check = try candidate.resourceValues(forKeys: [.quarantinePropertiesKey])
                guard check.quarantineProperties != nil else { throw AppReleaseServiceError.quarantineFailed }
            } catch {
                try? fm.removeItem(at: candidate)
                throw AppReleaseServiceError.quarantineFailed
            }
            return candidate
        }
        throw AppReleaseServiceError.destination
    }
}

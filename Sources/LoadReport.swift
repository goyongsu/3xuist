import Foundation

// Shareable incident report: explicit allowlists, never raw status JSON,
// profiles, SSH configuration, command lines, log strings or credentials.
struct LoadSample: Encodable, Sendable {
    let time: Date
    let value: Double
}

struct LoadSeries: Encodable, Sendable {
    let metric: String
    let unit: String
    let availableSamples: Int
    let samples: [LoadSample]
}

enum LoadSourceState: String, Encodable, Sendable, Equatable {
    case fresh, unavailable, notConfigured, notConnected, empty
}

struct LoadPanelSnapshot: Encodable, Sendable {
    let capturedAt: Date
    let panelVersion: String?
    let xrayVersion: String?
    let metrics: [String: Double]
}

struct LoadProcess: Encodable, Sendable {
    let pid: Int
    let name: String
    let rssKiB: Int64
    let swapKiB: Int64?
    let threads: Int?
    let cpuPercentOfOneCore: Double?
}

struct LoadSwapArea: Encodable, Sendable {
    let isStandardSwapfile: Bool
    let kind: String
    let sizeKiB: Int64
    let usedKiB: Int64
    let priority: Int
}

struct LoadSSHSnapshot: Encodable, Sendable {
    let capturedAt: Date
    let memoryKiB: [String: Int64]
    let swapAreas: [LoadSwapArea]
    let metrics: [String: Double]
    let processes: [LoadProcess]
    let helperReady: Bool
    let helperState: String
}

struct ServerLoadReport: Encodable, Sendable {
    let schema = 1
    let applicationVersion: String
    let requestedAt: Date
    let completedAt: Date
    let historyWindowHours = 24
    let sshState: LoadSourceState
    let ssh: LoadSSHSnapshot?
    let previousSSH: [LoadSSHSnapshot]
    let panel: LoadPanelSnapshot?
    let panelHistoryState: LoadSourceState
    let panelHistory: [LoadSeries]
    let cachedPanelHistory: [LoadSeries]
    let localPanelHistory: [LoadSeries]
    let privacy = "No profile, host, user, client, key, credential, raw response or log. Unrecognized process names are grouped as other. Swap paths are omitted."
    let sampling = "Manual SSH samples only; panel history depends on retention. CPU process percent uses one logical core (may exceed 100). Unavailable fields are omitted. No background SSH polling."

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }
}

enum LoadReportBuilder {
    static let historySeconds: Double = 86_400
    static let seriesLimit = 6_000
    static func nonnegative(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return value
    }
    static func validVersion(_ raw: String) -> String? {
        guard raw.count <= 40,
              raw.range(of: "^v?[0-9]+(\\.[0-9]+){2}(-(alpha|beta|rc)([.0-9]+)?)?$", options: .regularExpression) != nil else { return nil }
        return raw
    }
    static func unit(_ metric: DashboardMetric) -> String {
        switch metric {
        case .cpu, .mem, .swap, .diskUsage: return "percent"
        case .netUp, .netDown: return "bytes_per_second"
        case .tcpCount, .udpCount: return "count"
        }
    }
    static func series(_ metric: DashboardMetric, samples: [LoadSample], at date: Date) -> LoadSeries? {
        let from = date.addingTimeInterval(-historySeconds)
        let until = date.addingTimeInterval(60)
        let valid = samples.filter {
            $0.time >= from && $0.time <= until && nonnegative($0.value) != nil
        }.sorted { $0.time < $1.time }
        guard !valid.isEmpty else { return nil }
        return LoadSeries(metric: metric.rawValue, unit: unit(metric), availableSamples: valid.count,
                          samples: Array(valid.suffix(seriesLimit)))
    }
    static func history(_ raw: JSONValue, at date: Date) -> [LoadSeries] {
        DashboardMetric.allCases.compactMap { metric in
            let samples: [LoadSample] = raw[metric.rawValue].array.compactMap { row in
                guard let stamp = row["t"].optionalNumber, stamp.isFinite, stamp > 0,
                      let value = nonnegative(row["v"].optionalNumber) else { return nil }
                let seconds = stamp > 1_000_000_000_000 ? stamp / 1000 : stamp
                return LoadSample(time: Date(timeIntervalSince1970: seconds), value: value)
            }
            return series(metric, samples: samples, at: date)
        }
    }
    static func panelSnapshot(_ raw: JSONValue, capturedAt: Date?) -> LoadPanelSnapshot? {
        guard let capturedAt else { return nil }
        var values: [String: Double] = [:]
        for metric in DashboardMetric.allCases {
            if let value = nonnegative(metric.snapshot(raw)) { values[metric.rawValue] = value }
        }
        let extras: [(String, Double?)] = [
            ("osUptimeSeconds", raw["uptime"].optionalNumber),
            ("panelUptimeSeconds", raw["appStats"]["uptime"].optionalNumber),
            ("panelMemoryBytes", raw["appStats"]["mem"].optionalNumber),
            ("panelThreads", raw["appStats"]["threads"].optionalNumber),
            ("memoryTotalBytes", raw["mem"]["total"].optionalNumber),
            ("memoryUsedBytes", raw["mem"]["current"].optionalNumber ?? raw["mem"]["used"].optionalNumber),
            ("swapTotalBytes", raw["swap"]["total"].optionalNumber),
            ("swapUsedBytes", raw["swap"]["current"].optionalNumber ?? raw["swap"]["used"].optionalNumber)
        ]
        for (key,value) in extras {
            if let value = nonnegative(value) { values[key] = value }
        }
        guard !values.isEmpty else { return nil }
        return LoadPanelSnapshot(capturedAt: capturedAt,
                                 panelVersion: validVersion(raw["panelVersion"].text),
                                 xrayVersion: validVersion(raw["xray"]["version"].text), metrics: values)
    }
    // /proc/comm is user-controlled. Allow only known diagnostic labels.
    // Unknown names stay identifiable by PID in the local UI, but not in the file.
    static func processName(_ raw: String) -> String {
        let name = raw.lowercased()
        if name.hasPrefix("xray") { return "xray" }
        if name.hasPrefix("3x-ui") || name.hasPrefix("x-ui") { return "3x-ui" }
        let known: Set<String> = ["systemd","systemd-journal","systemd-logind","systemd-network",
            "systemd-resolve","sshd","nginx","caddy","postgres","redis-server","dockerd","containerd",
            "containerd-shim","python","python3","bash","sh","zsh","node","java","mysqld","mariadbd",
            "cron","rsyslogd","journald","kswapd0","kcompactd0","kthreadd","dbus-daemon","systemctl",
            "fail2ban-server","apt","apt-get","unattended-upgr", "warp-svc", "adguardhome", "uvicorn", "mtproxy", "mtproto-proxy", "tproxy-server"]
        if known.contains(name) { return name }
        if name.hasPrefix("kworker/") { return "kworker" }
        return "other"
    }
    static func sshSnapshot(_ report: SSHReport, capturedAt: Date) -> LoadSSHSnapshot {
        let keys: Set<String> = ["MemTotal","MemAvailable","MemFree","Buffers","Cached","SReclaimable",
            "Slab","AnonPages","Shmem","Dirty","Writeback","SwapTotal","SwapFree","SwapCached"]
        let mem = report.mem.filter { keys.contains($0.key) && $0.value >= 0 }
        let areas = report.swaps.filter { $0.sizeKiB >= 0 && $0.usedKiB >= 0 }.prefix(128).map {
            LoadSwapArea(isStandardSwapfile: $0.path == "/swapfile",
                         kind: ["file","partition"].contains($0.kind) ? $0.kind : "other",
                         sizeKiB: $0.sizeKiB, usedKiB: $0.usedKiB, priority: $0.priority)
        }
        var metrics: [String: Double] = [:]
        let candidates: [(String, Double?)] = [
            ("swapInBytesPerSecond", report.swapIn), ("swapOutBytesPerSecond", report.swapOut),
            ("memoryPSISome10sPercent", report.psiSome), ("memoryPSIFull10sPercent", report.psiFull),
            ("swappiness", report.swappiness.map { Double($0) }),
            ("cpuBusyPercent", report.cpuBusyPercent), ("cpuIowaitPercent", report.cpuIowaitPercent),
            ("cpuStealPercent", report.cpuStealPercent), ("cpuPSISome10sPercent", report.cpuPsiSome),
            ("ioPSISome10sPercent", report.ioPsiSome), ("ioPSIFull10sPercent", report.ioPsiFull),
            ("sampleSeconds", report.sampleSeconds), ("processSampleSeconds", report.processSampleSeconds),
            ("logicalCpuCount", report.logicalCpuCount.map { Double($0) }), ("osUptimeSeconds", report.osUptimeSeconds),
            ("majorPageFaultsPerSecond", report.majorPageFaultsPerSecond),
            ("oomKillsSinceBoot", report.oomKillsSinceBoot.map { Double($0) })
        ]
        for (key,value) in candidates {
            if let value = nonnegative(value) { metrics[key] = value }
        }
        if let avg = report.loadAverage, avg.count == 3 {
            for (index, key) in ["loadAverage1m","loadAverage5m","loadAverage15m"].enumerated() {
                if let value = nonnegative(avg[index]) { metrics[key] = value }
            }
        }
        let processes = report.processes.filter { $0.pid > 0 && $0.rssKiB >= 0 }.prefix(40).map {
            LoadProcess(pid: $0.pid, name: processName($0.name), rssKiB: $0.rssKiB,
                        swapKiB: $0.swapKiB.flatMap { $0 >= 0 ? $0 : nil },
                        threads: $0.threads.flatMap { $0 >= 0 ? $0 : nil },
                        cpuPercentOfOneCore: nonnegative($0.cpuPercentOfOneCore))
        }
        let state = ["inactive","active","activating","deactivating","failed","unavailable"].contains(report.unitState)
            ? report.unitState : "unknown"
        return LoadSSHSnapshot(capturedAt: capturedAt, memoryKiB: mem, swapAreas: areas, metrics: metrics,
                               processes: processes, helperReady: report.helperReady, helperState: state)
    }
}

import Foundation

@main struct LoadReportSmoke {
    static func main() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fixture = """
        {"schema":1,"mem":{"MemTotal":2000000,"MemAvailable":1200000,"SwapTotal":131068,"SwapFree":16000,"Cached":150000,"private_marker":1234},"swaps":[{"path":"/home/secret-user/private-swap","kind":"file","sizeKiB":131068,"usedKiB":115068,"priority":-2}],"swapIn":100,"swapOut":0,"psiSome":0,"psiFull":0,"swappiness":10,"cpuBusyPercent":25.5,"cpuIowaitPercent":3,"cpuStealPercent":2,"loadAverage":[1,2,3],"cpuPsiSome":0.2,"ioPsiSome":0.1,"ioPsiFull":0.0,"sampleSeconds":1.5,"processSampleSeconds":1.6,"processes":[{"pid":20,"name":"xray-linux-amd64","rssKiB":123456,"swapKiB":120,"threads":5,"cpuPercentOfOneCore":125},{"pid":21,"name":"secret-process-name","rssKiB":100,"swapKiB":3,"threads":2}],"helperReady":true,"unitState":"secret-unit-state","unitResult":"secret-unit-result","clientData":"secret-client-data"}
        """
        let rawSSH = try SSHReport.decode(Data(fixture.utf8))
        let ssh = LoadReportBuilder.sshSnapshot(rawSSH, capturedAt: now)
        precondition(ssh.metrics["cpuBusyPercent"] == 25.5)
        precondition(ssh.metrics["loadAverage15m"] == 3)
        precondition(ssh.memoryKiB["Cached"] == 150000 && ssh.memoryKiB["private_marker"] == nil)
        precondition(ssh.processes.map(\.name) == ["xray","other"])
        precondition(LoadReportBuilder.processName("warp-svc") == "warp-svc")
        precondition(LoadReportBuilder.processName("AdGuardHome") == "adguardhome")
        precondition(LoadReportBuilder.processName("uvicorn") == "uvicorn")
        precondition(ssh.processes[0].cpuPercentOfOneCore == 125)
        precondition(ssh.helperState == "unknown" && ssh.swapAreas[0].isStandardSwapfile == false)

        let privateStatus: JSONValue = .object([
            "cpu": .number(5), "mem": .object(["total":.integer(100), "current":.integer(40)]),
            "panelVersion": .string("3.12.0"), "xray": .object(["version":.string("secret-xray-url")]),
            "publicIP": .string("private-host.example"), "password": .string("secret-password"),
            "clients": .array([.string("secret-client-email")])
        ])
        let panel = LoadReportBuilder.panelSnapshot(privateStatus, capturedAt: now)
        precondition(panel?.metrics["mem"] == 40)
        precondition(panel?.panelVersion == "3.12.0" && panel?.xrayVersion == nil)

        func row(_ time: Double, _ value: JSONValue) -> JSONValue {
            .object(["t": .number(time), "v": value, "extra": .string("secret-history-data")])
        }
        let epoch = now.timeIntervalSince1970
        let input: JSONValue = .object([
            "cpu": .array([row(epoch-120,.number(4)), row((epoch-20)*1000,.number(5)), row(epoch-90_000,.number(100)), row(epoch+100,.number(1)), row(epoch,.string("NaN"))]),
            "password": .array([row(epoch,.number(100))])
        ])
        let history = LoadReportBuilder.history(input, at: now)
        precondition(history.count == 1 && history[0].metric == "cpu" && history[0].samples.count == 2)
        precondition(history[0].unit == "percent" && history[0].samples.last?.value == 5)
        let many = (0..<7_000).map { LoadSample(time: now.addingTimeInterval(-Double($0)), value: Double($0)) }
        let capped = LoadReportBuilder.series(.mem, samples: many, at: now)
        precondition(capped?.availableSamples == 7000 && capped?.samples.count == LoadReportBuilder.seriesLimit)

        let payload = ServerLoadReport(applicationVersion:"1.0.1-beta", requestedAt:now, completedAt:now,
            sshState:.fresh, ssh:ssh, previousSSH:[ssh], panel:panel,
            panelHistoryState:.fresh, panelHistory:history, cachedPanelHistory:[], localPanelHistory:[])
        let data = try payload.encoded()
        let text = String(decoding: data, as: UTF8.self)
        for marker in ["secret-user","secret-process-name","secret-unit-state","secret-unit-result","secret-client-data",
                       "secret-password","private-host.example","secret-client-email","secret-history-data","secret-xray-url","private_marker"] {
            precondition(!text.contains(marker), "Private marker leaked: "+marker)
        }
        precondition(text.contains("cpuPercentOfOneCore") && text.contains("1.0.1-beta"))
        let partial = ServerLoadReport(applicationVersion:"1.0.1-beta", requestedAt:now, completedAt:now,
            sshState:.unavailable, ssh:nil, previousSSH:[ssh], panel:nil,
            panelHistoryState:.notConnected, panelHistory:[], cachedPanelHistory:[], localPanelHistory:history)
        let partialData = try partial.encoded()
        precondition(String(decoding: partialData, as: UTF8.self).contains("unavailable"))
        print("PASS: incident report allowlists, SSH CPU/memory, date window, capped history and partial export")
    }
}

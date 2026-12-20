import Foundation
import Darwin

struct SSHConfiguration: Codable, Equatable, Sendable {
    var panelAddress: String = ""
    var host: String = ""
    var port: Int = 22
    var user: String = ""
    var identityPath: String = ""

    var valid: Bool {
        let dns = host.range(of: "^[A-Za-z0-9][A-Za-z0-9.-]{0,252}$", options: .regularExpression) != nil
        var ipv6 = in6_addr()
        let ip6 = host.contains(":") && host.withCString { inet_pton(AF_INET6, $0, &ipv6) == 1 }
        let login = user.range(of: "^[A-Za-z_][A-Za-z0-9_.-]{0,63}$", options:.regularExpression) != nil
        return (dns || ip6) && login && (1...65535).contains(port) &&
            (identityPath.isEmpty || (identityPath.hasPrefix("/") && !identityPath.contains("\n") && !identityPath.contains("\r") && !identityPath.contains("\0")))
    }
    var destination: String { "\(user)@\(host):\(port)" }
    // Keychain access is scoped to the explicitly selected identity. An empty
    // path retains the old agent/default-identity-only, non-interactive mode.
    var usesKeychain: Bool { !identityPath.isEmpty }

    func validateIdentityFile() throws {
        guard usesKeychain else { return }
        var directory: ObjCBool = false
        let fm = FileManager.default
        guard fm.fileExists(atPath: identityPath, isDirectory: &directory), !directory.boolValue,
              fm.isReadableFile(atPath: identityPath) else {
            throw SSHFailure.message("Выбранный SSH-ключ не найден или недоступен для чтения. Выберите приватный ключ на Mac заново.")
        }
    }

    // Local OpenSSH, strict host verification and public-key authentication.
    // No arbitrary shell input or implicit ~/.ssh/config ProxyCommands.
    func arguments(command: String) throws -> [String] {
        guard valid else { throw SSHFailure.message("Проверьте адрес, SSH-порт, пользователя и путь ключа.") }
        var result = ["-F","/dev/null","-T","-o","StrictHostKeyChecking=yes",
                      "-o","UpdateHostKeys=no","-o","PreferredAuthentications=publickey",
                      "-o","PasswordAuthentication=no","-o","KbdInteractiveAuthentication=no",
                      "-o","GSSAPIAuthentication=no","-o","PubkeyAuthentication=yes",
                      "-o","ClearAllForwardings=yes","-o","ForwardAgent=no","-o","ProxyCommand=none",
                      "-o","PermitLocalCommand=no","-o","ConnectTimeout=8",
                      "-o","ServerAliveInterval=5","-o","ServerAliveCountMax=2",
                      "-p",String(port),"-l",user]
        if usesKeychain {
            // Apple OpenSSH may skip Keychain passphrase retrieval in BatchMode.
            // No server password is allowed. The subprocess environment below
            // forces a non-interactive askpass fallback, not a terminal prompt.
            result += ["-o","BatchMode=no","-o","UseKeychain=yes",
                       "-o","AddKeysToAgent=no","-o","NumberOfPasswordPrompts=1",
                       "-o","IdentitiesOnly=yes","-i",identityPath]
        } else {
            result += ["-o","BatchMode=yes","-o","UseKeychain=no","-o","AddKeysToAgent=no"]
        }
        result += ["--",host,command]
        return result
    }
}

struct SSHSwap: Decodable, Identifiable, Sendable {
    var id: String { path }
    let path: String
    let kind: String
    let sizeKiB: Int64
    let usedKiB: Int64
    let priority: Int
}
struct SSHProcess: Decodable, Identifiable, Sendable {
    var id: Int { pid }
    let pid: Int
    let name: String
    let rssKiB: Int64
    let swapKiB: Int64?
    let threads: Int?
    let cpuPercentOfOneCore: Double?
    var isService: Bool {
        ["xray","x-ui","3x-ui"].contains { name.lowercased().hasPrefix($0) }
    }
}
struct SSHReport: Decodable, Sendable {
    let schema: Int
    let mem: [String:Int64]
    let swaps: [SSHSwap]
    let swapIn: Double?
    let swapOut: Double?
    let psiSome: Double?
    let psiFull: Double?
    let swappiness: Int?
    let cpuBusyPercent: Double?
    let cpuIowaitPercent: Double?
    let cpuStealPercent: Double?
    let loadAverage: [Double]?
    let cpuPsiSome: Double?
    let ioPsiSome: Double?
    let ioPsiFull: Double?
    let sampleSeconds: Double?
    let processSampleSeconds: Double?
    let logicalCpuCount: Int?
    let osUptimeSeconds: Double?
    let majorPageFaultsPerSecond: Double?
    let oomKillsSinceBoot: Int64?
    let processes: [SSHProcess]
    let helperReady: Bool
    let unitState: String
    let unitResult: String?
    var total: Int64 { mem["MemTotal"] ?? 0 }
    var available: Int64 { mem["MemAvailable"] ?? 0 }
    var swapTotal: Int64 { mem["SwapTotal"] ?? 0 }
    var swapFree: Int64 { mem["SwapFree"] ?? 0 }
    var swapUsed: Int64 { max(0,swapTotal-swapFree) }
    var reserve: Int64 { max(256*1024,(total+3)/4) }
    var required: Int64 { swapUsed+reserve }

    static func decode(_ data: Data) throws -> SSHReport {
        let value = try JSONDecoder().decode(Self.self,from:data)
        guard value.schema==1, value.total>0, value.total<1_000_000_000_000,
              value.mem["MemAvailable"] != nil, value.mem["SwapTotal"] != nil, value.mem["SwapFree"] != nil,
              value.available>=0, value.available<=value.total, value.swapTotal>=0, value.swapTotal<1_000_000_000_000,
              value.swapFree>=0, value.swapFree<=value.swapTotal, value.processes.count<=40,
              value.swaps.count<=128 else { throw SSHFailure.message("Некорректный диагностический ответ.") }
        return value
    }
    var blockReason: String? {
        if swapUsed == 0 { return "Подкачка уже пуста." }
        guard swaps.count==1, swaps[0].path=="/swapfile",swaps[0].kind=="file",
              swaps[0].priority == -2, swaps[0].sizeKiB==swapTotal else {
            return "Очистка поддерживает только один стандартный /swapfile."
        }
        guard helperReady else { return "Для очистки нужен ограниченный помощник на сервере и отдельная непривилегированная SSH-учётная запись." }
        guard unitState=="inactive" else { return "Служба не в состоянии inactive. Проверьте её журнал и состояние swap." }
        guard available>=required else { return "Недостаточно доступной RAM с учётом защитного резерва." }
        guard let si=swapIn,let so=swapOut,let some=psiSome,let full=psiFull,
              si==0,so==0,some>=0,some<=0.5,full>=0,full<=0.1 else {
            return "Есть активность swap, давление на память или отсутствуют необходимые метрики."
        }
        return nil
    }
}
enum SSHFailure: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text)=self { return text }; return nil }
}
enum SSHTransport {
    static let resetCommand = "/usr/bin/sudo -n /usr/local/sbin/3xuist-swap-reset"
    static let connectionCheckCommand = "/usr/bin/true"
    static let deniedAskpass = "/usr/bin/false"
    static func environment(_ inherited: [String:String]) -> [String:String] {
        var result = inherited
        // Do not invoke a caller-supplied SSH_ASKPASS helper or read a terminal.
        // Only Apple's own OpenSSH may retrieve a stored keychain passphrase.
        result["SSH_ASKPASS_REQUIRE"] = "force"
        result["SSH_ASKPASS"] = deniedAskpass
        result.removeValue(forKey: "SSH_ASKPASS_PROMPT")
        return result
    }
    static func failureMessage(status: Int32, detail: String) -> String {
        let raw = String(detail.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2500))
        let lower = raw.lowercased()
        let hint: String
        if status != 255 {
            hint = "Удалённая команда завершилась с ошибкой. Проверьте её разрешения и состояние сервера."
        } else if lower.contains("remote host identification has changed") || lower.contains("host key verification failed") || lower.contains("host key is known") {
            hint = "Не удалось подтвердить ключ хоста. Сначала сверьте отпечаток с сервером; проверка known_hosts не отключается."
        } else if lower.contains("bad permissions") || lower.contains("unprotected private key file") {
            hint = "OpenSSH отклонил права доступа к приватному ключу. Проверьте владельца и ограничьте доступ к файлу."
        } else if lower.contains("invalid format") || lower.contains("error in libcrypto") {
            hint = "OpenSSH не смог прочитать формат ключа. Выберите приватный ключ OpenSSH (не .pub) или используйте уже настроенный SSH-agent."
        } else if lower.contains("permission denied") || lower.contains("agent refused operation") || lower.contains("incorrect passphrase") || lower.contains("sign_and_send_pubkey") {
            hint = "SSH-аутентификация не пройдена. Проверьте пользователя, выбранный приватный ключ и его доступность в SSH-agent или Keychain. Если passphrase ещё не сохранена, один раз добавьте ключ через ssh-add --apple-use-keychain в Терминале."
        } else if lower.contains("connection timed out") || lower.contains("operation timed out") || lower.contains("connection refused") || lower.contains("could not resolve hostname") || lower.contains("no route to host") {
            hint = "Не удалось установить SSH-соединение. Проверьте адрес, порт и доступность сервера."
        } else {
            hint = "Проверьте ключ, известный хост и права команды."
        }
        return "SSH, код \(status). "+hint+(raw.isEmpty ? "" : "\n"+raw)
    }
    static var diagnosticCommand: String {
        // The script is a fixed bundled literal. Never interpolate a host,
        // path, server response, or credential into the remote shell.
        "exec /usr/bin/python3 -I -c " + shellQuote(diagnosticScript)
    }
    static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of:"'",with:"'\"'\"'") + "'"
    }
    static func check(_ config: SSHConfiguration) async throws {
        _ = try await Task.detached(priority: .utility) {
            try run(config, command: connectionCheckCommand, timeout: 20)
        }.value
    }
    static func diagnostic(_ config: SSHConfiguration) async throws -> SSHReport {
        let data = try await Task.detached(priority:.utility) {
            try run(config,command:diagnosticCommand,timeout:30)
        }.value
        return try SSHReport.decode(data)
    }
    static func reset(_ config: SSHConfiguration) async throws {
        guard config.user != "root" else { throw SSHFailure.message("Для очистки нужна непривилегированная SSH-учётная запись.") }
        let data = try await Task.detached(priority:.utility) {
            try run(config,command:resetCommand,timeout:155)
        }.value
        guard String(data:data,encoding:.utf8)?.trimmingCharacters(in:.whitespacesAndNewlines) == "3XUIST_SWAP_RESET_OK" else {
            throw SSHFailure.message("Сервер не подтвердил завершение операции. Не повторяйте её без новой диагностики.")
        }
    }
    static func run(_ config: SSHConfiguration, command: String, timeout: TimeInterval) throws -> Data {
        guard FileManager.default.isExecutableFile(atPath:"/usr/bin/ssh") else { throw SSHFailure.message("Системный OpenSSH не найден.") }
        try config.validateIdentityFile()
        guard FileManager.default.isExecutableFile(atPath: deniedAskpass) else {
            throw SSHFailure.message("Системный механизм безопасного отказа от интерактивного SSH-ввода не найден.")
        }
        let args=try config.arguments(command:command)
        let fm=FileManager.default
        let scratch=fm.temporaryDirectory.appendingPathComponent("3xuist-ssh-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:scratch,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:scratch) }
        let out=scratch.appendingPathComponent("stdout")
        let err=scratch.appendingPathComponent("stderr")
        guard fm.createFile(atPath:out.path,contents:nil,attributes:[.posixPermissions:0o600]),
              fm.createFile(atPath:err.path,contents:nil,attributes:[.posixPermissions:0o600]) else {
            throw SSHFailure.message("Нет доступа к временным файлам диагностики.")
        }
        let output=try FileHandle(forWritingTo:out)
        let errors=try FileHandle(forWritingTo:err)
        defer { try? output.close();try? errors.close() }
        let proc=Process()
        proc.executableURL=URL(fileURLWithPath:"/usr/bin/ssh")
        proc.arguments=args
        proc.environment=environment(ProcessInfo.processInfo.environment)
        proc.standardInput=FileHandle.nullDevice
        proc.standardOutput=output
        proc.standardError=errors
        try proc.run()
        let deadline=ProcessInfo.processInfo.systemUptime+timeout
        func size(_ url:URL)->Int {
            (try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0
        }
        while proc.isRunning && ProcessInfo.processInfo.systemUptime<deadline && size(out)+size(err)<1_000_000 {
            Thread.sleep(forTimeInterval:0.1)
        }
        if proc.isRunning {
            proc.terminate()
            Thread.sleep(forTimeInterval:0.3)
            if proc.isRunning { Darwin.kill(proc.processIdentifier,SIGKILL) }
            proc.waitUntilExit()
            throw SSHFailure.message("SSH: превышен лимит времени или объёма ответа. Если запускалась очистка, серверная служба может ещё работать.")
        }
        proc.waitUntilExit()
        guard size(out)+size(err)<1_000_000 else { throw SSHFailure.message("Слишком большой SSH-ответ.") }
        guard proc.terminationStatus==0 else {
            let raw=String(data:try Data(contentsOf:err),encoding:.utf8) ?? ""
            throw SSHFailure.message(failureMessage(status: proc.terminationStatus, detail: raw))
        }
        return try Data(contentsOf:out)
    }
    static let diagnosticScript = #"""
import os, json, pathlib, time, subprocess
P = pathlib.Path
def numeric(path, wanted):
    out = {}
    for line in P(path).read_text().splitlines():
        parts = line.replace(":", " ", 1).split()
        if len(parts) >= 2 and parts[0] in wanted:
            out[parts[0]] = int(parts[1])
    return out
def cpu_ticks():
    try:
        # First eight counters exclude guest/guest_nice, already counted.
        parts = P("/proc/stat").read_text().splitlines()[0].split()
        if parts[0] != "cpu" or len(parts) < 9:
            return None
        return [int(x) for x in parts[1:9]]
    except (OSError, ValueError, IndexError):
        return None

def process_ticks():
    result = {}
    for p in P("/proc").iterdir():
        if not p.name.isdigit():
            continue
        try:
            # stat contains comm (not cmdline); discard comm and only read numbers.
            fields = (p/"stat").read_text().rsplit(")", 1)[1].split()
            result[int(p.name)] = (int(fields[19]), int(fields[11])+int(fields[12]))
        except (OSError, ValueError, IndexError):
            pass
    return result

cpu_start = time.monotonic()
proc_a = process_ticks()
cpu_a = cpu_ticks()
vmkeys = ("pswpin", "pswpout", "pgmajfault", "oom_kill")
a = numeric("/proc/vmstat", vmkeys)
start = time.monotonic()
time.sleep(1.5)
b = numeric("/proc/vmstat", vmkeys)
elapsed = time.monotonic() - start
cpu_b = cpu_ticks()
proc_b = process_ticks()
cpu_elapsed = time.monotonic() - cpu_start
page = os.sysconf("SC_PAGE_SIZE")
ticks = os.sysconf("SC_CLK_TCK")
def counter_rate(k):
    if k not in a or k not in b or b[k] < a[k]:
        return None
    return (b[k]-a[k])/elapsed
def rate(k):
    value = counter_rate(k)
    return value * page if value is not None else None
def process_cpu(pid):
    before, after = proc_a.get(pid), proc_b.get(pid)
    if not before or not after or before[0] != after[0] or after[1]<before[1]:
        return None
    return 100.0*(after[1]-before[1])/ticks/cpu_elapsed
cpu_busy = cpu_wait = cpu_steal = None
if cpu_a and cpu_b:
    d = [new-old for old,new in zip(cpu_a,cpu_b)]
    if min(d)>=0 and sum(d)>0:
        total = sum(d)
        cpu_busy = 100.0*(d[0]+d[1]+d[2]+d[5]+d[6])/total
        cpu_wait = 100.0*d[4]/total
        cpu_steal = 100.0*d[7]/total
load = None
try:
    load = [float(x) for x in P("/proc/loadavg").read_text().split()[:3]]
    if len(load)!=3:
        load = None
except (OSError, ValueError):
    pass
uptime = None
try:
    uptime = float(P("/proc/uptime").read_text().split()[0])
except (OSError, ValueError, IndexError):
    pass
mem = numeric("/proc/meminfo", ("MemTotal","MemAvailable","MemFree","Buffers","Cached","SReclaimable","Slab","AnonPages","Shmem","Dirty","Writeback","SwapTotal","SwapFree","SwapCached"))
swaps = []
for line in P("/proc/swaps").read_text().splitlines()[1:]:
    f = line.split()
    if len(f) == 5:
        swaps.append(dict(path=f[0], kind=f[1], sizeKiB=int(f[2]), usedKiB=int(f[3]), priority=int(f[4])))
def pressure(resource):
    result = {}
    try:
        for row in P("/proc/pressure").joinpath(resource).read_text().splitlines():
            f = row.split()
            result[f[0]] = float(next(x.split("=")[1] for x in f[1:] if x.startswith("avg10=")))
    except (OSError,ValueError,StopIteration,IndexError):
        pass
    return result
psi = pressure("memory")
cpu_psi = pressure("cpu")
io_psi = pressure("io")
processes = []
for p in P("/proc").iterdir():
    if not p.name.isdigit():
        continue
    try:
        fields = {}
        for line in (p/"status").read_text().splitlines():
            if ":" in line:
                key,value = line.split(":",1)
                if key in ("Name","VmRSS","VmSwap","Threads"):
                    fields[key] = value.strip()
        if "VmRSS" not in fields:
            continue
        def value(key):
            return int(fields[key].split()[0]) if key in fields else None
        name = fields.get("Name","")[:64]
        processes.append(dict(pid=int(p.name),name=name,rssKiB=value("VmRSS"),swapKiB=value("VmSwap"),threads=value("Threads"),cpuPercentOfOneCore=process_cpu(int(p.name))))
    except (OSError,ValueError,IndexError):
        pass
# Include both services even if not among top processes. No cmdline/env.
top = sorted(processes,key=lambda p:p["rssKiB"],reverse=True)[:12]
top += sorted(processes,key=lambda p:p["swapKiB"] or 0,reverse=True)[:8]
top += sorted(processes,key=lambda p:p["cpuPercentOfOneCore"] or 0,reverse=True)[:8]
top += [p for p in processes if p["name"].lower().startswith(("xray","x-ui","3x-ui"))][:12]
top = list({p["pid"]:p for p in top}.values())
helper = False
state = "unavailable"
unitresult = None
try:
    r = subprocess.run(["/usr/bin/systemctl","show","3xuist-swap-reset.service","-p","LoadState","-p","ActiveState","-p","Result"],capture_output=True,text=True,timeout=3)
    info = dict(line.split("=",1) for line in r.stdout.splitlines() if "=" in line)
    state = info.get("ActiveState","unavailable")
    unitresult = info.get("Result")
    if os.geteuid()!=0 and info.get("LoadState")=="loaded" and P("/usr/local/sbin/3xuist-swap-reset").is_file():
        r = subprocess.run(["/usr/bin/sudo","-n","-l","--","/usr/local/sbin/3xuist-swap-reset"],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=3)
        helper = r.returncode==0
except (OSError,subprocess.TimeoutExpired):
    pass
try:
    swappiness = int(P("/proc/sys/vm/swappiness").read_text())
except (OSError,ValueError):
    swappiness = None
print(json.dumps(dict(schema=1,mem=mem,swaps=swaps,swapIn=rate("pswpin"),swapOut=rate("pswpout"),psiSome=psi.get("some"),psiFull=psi.get("full"),swappiness=swappiness,cpuBusyPercent=cpu_busy,cpuIowaitPercent=cpu_wait,cpuStealPercent=cpu_steal,loadAverage=load,cpuPsiSome=cpu_psi.get("some"),ioPsiSome=io_psi.get("some"),ioPsiFull=io_psi.get("full"),sampleSeconds=elapsed,processSampleSeconds=cpu_elapsed,logicalCpuCount=os.cpu_count(),osUptimeSeconds=uptime,majorPageFaultsPerSecond=counter_rate("pgmajfault"),oomKillsSinceBoot=b.get("oom_kill"),processes=top,helperReady=helper,unitState=state,unitResult=unitresult)))
"""#
}

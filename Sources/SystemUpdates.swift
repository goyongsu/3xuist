import Foundation

struct SystemServiceUpdate: Codable, Identifiable, Sendable {
    let id: String
    let unit: String?
    let state: String
    let package: String?
    let installed: String?
    let candidate: String?
    let updateState: String
    static let known: [String: (String, String, [String], [String])] = [
        "warp": ("Cloudflare WARP", "cloud", ["cloudflare-warp", "cloudflare-mesh"], ["warp-svc.service"]),
        "adguard": ("AdGuard Home", "shield.checkered", ["adguardhome"], ["AdGuardHome.service", "adguardhome.service"]),
        "nginx": ("Nginx", "server.rack", ["nginx", "nginx-core", "nginx-full", "nginx-light"], ["nginx.service"]),
        "fail2ban": ("Fail2ban", "shield", ["fail2ban"], ["fail2ban.service"]),
        "uvicorn": ("Uvicorn", "bolt.horizontal", ["uvicorn", "python3-uvicorn"], ["uvicorn.service"]),
        "caddy": ("Caddy", "network", ["caddy"], ["caddy.service"]),
        "mtproxy": ("MTProxy", "paperplane", ["mtproxy"], ["mtproxy.service"]),
        "tproxy": ("TG Proxy", "paperplane", [], ["tproxy-server.service"]),
        "ssh": ("OpenSSH", "terminal", ["openssh-server"], ["ssh.service", "sshd.service"]),
        "unattended": ("Unattended Upgrades", "clock.arrow.circlepath", ["unattended-upgrades"], ["unattended-upgrades.service"]),
    ]
    var title: String { Self.known[id]?.0 ?? "Сервис" }
    var symbol: String { Self.known[id]?.1 ?? "gearshape" }
    var stateLabel: String {
        switch state {
        case "active": return "Работает / активен"
        case "inactive": return "Неактивен"
        case "failed": return "Ошибка"
        case "activating", "deactivating", "reloading": return "Переходное состояние"
        default: return "Состояние не определено"
        }
    }
    var valid: Bool {
        guard let definition = Self.known[id],
              ["active", "inactive", "failed", "activating", "deactivating", "reloading", "unknown"].contains(state),
              ["available", "current", "unknown"].contains(updateState) else { return false }
        if let unit, !definition.3.contains(unit) { return false }
        if let package, !definition.2.contains(package) { return false }
        if package == nil && (installed != nil || candidate != nil) { return false }
        if package != nil && installed == nil { return false }
        if let installed, !SystemUpdateSnapshot.validVersion(installed) { return false }
        if let candidate, !SystemUpdateSnapshot.validVersion(candidate) { return false }
        if updateState == "available" && (installed == nil || candidate == nil || installed == candidate) { return false }
        if updateState == "current" && (installed == nil || installed != candidate) { return false }
        return true
    }
}
struct SystemPackageUpdate: Codable, Identifiable, Sendable {
    let name: String
    let installed: String
    let candidate: String
    var id: String { name }
    var valid: Bool {
        name.range(of: "^[a-z0-9][a-z0-9+.-]{0,99}$", options: .regularExpression) != nil &&
        SystemUpdateSnapshot.validVersion(installed) && SystemUpdateSnapshot.validVersion(candidate) && installed != candidate
    }
}
struct SystemUpdateSnapshot: Codable, Sendable {
    let schema: Int
    let aptSupported: Bool
    let aptMetadataPresent: Bool
    let aptUpdateStamp: Double?
    let upgradableCount: Int?
    let packages: [SystemPackageUpdate]
    let services: [SystemServiceUpdate]
    static func validVersion(_ value: String) -> Bool {
        value.range(of: "^[A-Za-z0-9][A-Za-z0-9.+:~_\\-]{0,159}$", options: .regularExpression) != nil
    }
    static func decode(_ data: Data) throws -> Self {
        let result = try JSONDecoder().decode(Self.self, from: data)
        guard result.schema == 1,
              result.services.count <= SystemServiceUpdate.known.count,
              Set(result.services.map(\.id)).count == result.services.count,
              result.services.allSatisfy(\.valid),
              result.packages.count <= 150, Set(result.packages.map(\.id)).count == result.packages.count,
              result.packages.allSatisfy(\.valid),
              !result.aptMetadataPresent || result.aptSupported,
              result.aptMetadataPresent || (result.upgradableCount == nil && result.packages.isEmpty && result.services.allSatisfy { $0.candidate == nil }),
              result.upgradableCount.map({ $0 >= result.packages.count && $0 <= 100_000 }) ?? result.packages.isEmpty,
              result.aptUpdateStamp.map({ $0.isFinite && $0 > 0 }) ?? true else {
            throw SSHFailure.message("Некорректный ответ проверки системных обновлений.")
        }
        return result
    }
}
struct SystemUpdateObservation {
    let snapshot: SystemUpdateSnapshot
    let checkedAt: Date
}
extension SSHTransport {
    static func systemUpdates(_ config: SSHConfiguration) async throws -> SystemUpdateSnapshot {
        // Fixed read-only collector: no arguments or service names from the UI.
        let command = "exec /usr/bin/python3 -I -c " + shellQuote(systemUpdatesScript)
        let data = try await Task.detached(priority: .utility) {
            try run(config, command: command, timeout: 45)
        }.value
        return try SystemUpdateSnapshot.decode(data)
    }
    static let systemUpdatesScript = #"""
"""Read-only service/package inventory. No network refresh, sudo or installs."""
import json
import os
from pathlib import Path
import re
import subprocess
import time

# id: package candidates, systemd names, exact /proc/comm aliases
SERVICES = {
    "warp": (("cloudflare-warp", "cloudflare-mesh"), ("warp-svc.service",), ("warp-svc",)),
    "adguard": (("adguardhome",), ("AdGuardHome.service", "adguardhome.service"), ("adguardhome",)),
    "nginx": (("nginx", "nginx-core", "nginx-full", "nginx-light"), ("nginx.service",), ("nginx",)),
    "fail2ban": (("fail2ban",), ("fail2ban.service",), ("fail2ban-server",)),
    "uvicorn": (("uvicorn", "python3-uvicorn"), ("uvicorn.service",), ("uvicorn",)),
    "caddy": (("caddy",), ("caddy.service",), ("caddy",)),
    "mtproxy": (("mtproxy",), ("mtproxy.service",), ("mtproto-proxy", "mtproxy")),
    "tproxy": ((), ("tproxy-server.service",), ("tproxy-server",)),
    "ssh": (("openssh-server",), ("ssh.service", "sshd.service"), ("sshd",)),
    "unattended": (("unattended-upgrades",), ("unattended-upgrades.service",), ("unattended-upgr",)),
}
ENV = {"PATH": "/usr/sbin:/usr/bin:/sbin:/bin", "LC_ALL": "C", "LANG": "C", "SYSTEMD_COLORS": "0", "SYSTEMD_PAGER": "", "HOME": "/nonexistent"}
VERSION_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9.+:~_\-]{0,159}\Z")
PACKAGE_RE = re.compile(r"[a-z0-9][a-z0-9+.-]{0,99}\Z")

def version(s):
    return s if VERSION_RE.fullmatch(s or "") else None

def run(args, timeout=5):
    if not os.path.isfile(args[0]):
        return None, ""
    try:
        p = subprocess.run(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, encoding="utf-8", errors="replace",
                           env=ENV, timeout=timeout, check=False)
        if len(p.stdout) > 500000:
            return None, ""
        return p.returncode, p.stdout
    except (OSError, subprocess.TimeoutExpired):
        return None, ""

def installed_packages(names):
    if not names:
        return {}
    _, output = run(["/usr/bin/dpkg-query", "-W", "-f=${db:Status-Abbrev}\t${binary:Package}\t${Version}\n", *names])
    result = {}
    for line in output.splitlines():
        fields = line.split("\t")
        if len(fields) != 3:
            continue
        status, pkg, ver = fields
        pkg = pkg.split(":", 1)[0]
        if len(status) >= 2 and status[1] == "i" and pkg in names and version(ver):
            result[pkg] = ver
    return result

def candidates(names):
    if not names:
        return {}
    code, output = run(["/usr/bin/apt-cache", "policy", *names], timeout=8)
    if code != 0:
        return {}
    result, pkg = {}, None
    for line in output.splitlines():
        if line and not line[0].isspace() and line.endswith(":"):
            name = line[:-1].split(":", 1)[0]
            pkg = name if name in names else None
        elif pkg and line.strip().startswith("Candidate:"):
            value = line.strip().partition(":")[2].strip()
            if version(value):
                result[pkg] = value
    return result

def update_state(installed, candidate):
    if not installed or not candidate:
        return "unknown"
    if installed == candidate:
        return "current"
    code, _ = run(["/usr/bin/dpkg", "--compare-versions", candidate, "gt", installed])
    return "available" if code == 0 else "unknown"  # never suggest a downgrade

def unit_states(names):
    # systemctl may return nonzero when some requested units do not exist.
    _, output = run(["/usr/bin/systemctl", "show", "--no-pager", "--property=Id,LoadState,ActiveState", *names], timeout=8)
    result = {}
    for block in output.split("\n\n"):
        values = dict(line.split("=", 1) for line in block.splitlines() if "=" in line)
        name, load = values.get("Id"), values.get("LoadState")
        if name in names and load not in (None, "not-found", "error"):
            state = values.get("ActiveState")
            result[name] = state if state in ("active", "inactive", "failed", "activating", "deactivating", "reloading") else "unknown"
    return result

def known_processes(proc=Path("/proc")):
    allowed = {alias for _, _, aliases in SERVICES.values() for alias in aliases}
    found = set()
    try:
        for entry in proc.iterdir():
            if not entry.name.isdigit():
                continue
            try:
                with (entry / "comm").open(encoding="utf-8", errors="replace") as f:
                    name = f.read(80).strip().lower()
                if name in allowed:
                    found.add(name)
            except OSError:
                pass
    except OSError:
        pass
    return found

def apt_updates():
    # apt list reads the locally cached package metadata; it never runs apt update.
    code, output = run(["/usr/bin/apt", "list", "--upgradable"], timeout=8)
    if code != 0:
        return None, []
    rows = {}
    for line in output.splitlines():
        m = re.fullmatch(r"([^/\s]+)/\S+\s+(\S+)\s+\S+\s+\[upgradable from: (\S+)\]", line.strip())
        if not m:
            if "[upgradable from:" in line:
                return None, []  # unknown shape must not look like zero updates
            continue
        pkg, candidate, installed = m.groups()
        if PACKAGE_RE.fullmatch(pkg) and version(installed) and version(candidate) and candidate != installed:
            rows[pkg] = {"name": pkg, "installed": installed, "candidate": candidate}
        else:
            return None, []
    return len(rows), [rows[k] for k in sorted(rows)[:150]]

def apt_stamp():
    try:
        stamp = Path("/var/lib/apt/periodic/update-success-stamp").stat().st_mtime
        if 0 < stamp <= time.time() + 60:
            return stamp
    except OSError:
        pass
    return None

def apt_metadata_present():
    try:
        return any(p.is_file() and p.stat().st_size > 0 and re.search(r"_Packages(?:\.[A-Za-z0-9]+)?$", p.name)
                   for p in Path("/var/lib/apt/lists").iterdir())
    except OSError:
        return False

def inventory():
    names = sorted({p for pkgs, _, _ in SERVICES.values() for p in pkgs})
    units = sorted({u for _, us, _ in SERVICES.values() for u in us})
    installed = installed_packages(names)
    apt = os.path.isfile("/usr/bin/apt") and os.path.isfile("/usr/bin/dpkg-query")
    metadata = apt and apt_metadata_present()
    available = candidates(sorted(installed)) if metadata else {}
    states = unit_states(units)
    processes = known_processes()
    services = []
    for key, (pkgs, us, aliases) in SERVICES.items():
        pkg = next((p for p in pkgs if p in installed), None)
        unit = next((u for u in us if u in states and states[u] == "active"), None)
        unit = unit or next((u for u in us if u in states), None)
        running = bool(processes.intersection(aliases))
        if not pkg and not unit and not running:
            continue
        state = states.get(unit, "active" if running else "unknown")
        inst, cand = installed.get(pkg), available.get(pkg)
        services.append({"id": key, "unit": unit, "state": state,
                         "package": pkg, "installed": inst, "candidate": cand,
                         "updateState": update_state(inst, cand)})
    count, updates = apt_updates() if metadata else (None, [])
    return {"schema": 1, "aptSupported": apt, "aptMetadataPresent": metadata, "aptUpdateStamp": apt_stamp() if apt else None,
            "upgradableCount": count, "packages": updates, "services": services}

if __name__ == "__main__":
    print(json.dumps(inventory(), separators=(",", ":")))
"""#
}

import Foundation

// Existing profiles decode with a missing kind and remain 3x-ui profiles.
enum ServerKind: String, Codable, CaseIterable, Identifiable {
    case panel, telegram, linux
    var id: String { rawValue }
    var title: String {
        switch self {case .panel: return "3x-ui"; case .telegram: return "Telegram Proxy"; case .linux: return "Linux-сервер"}
    }
    var symbol: String {
        switch self {case .panel: return "server.rack"; case .telegram: return "paperplane"; case .linux: return "terminal"}
    }
}

struct LinuxService: Codable, Identifiable, Sendable {
    let id: String
    let state: String?
    let substate: String?
    let kind: String?
    let result: String?
    let memoryBytes: Double?
    let cpuNanoseconds: Double?
    let tasks: Double?
    let restarts: Double?
    let mainPID: Double?
    let started: String?
    let lastTrigger: String?
    let nextTrigger: String?
    static let known = ["mtproxy.service","tproxy-server.service","caddy.service","tproxy-firewall.service","refresh-mtproxy-config.service","refresh-mtproxy-config.timer"]
    var title: String {
        switch id {
        case "mtproxy.service": return "MTProxy"
        case "tproxy-server.service": return "TG Proxy"
        case "caddy.service": return "Caddy"
        case "tproxy-firewall.service": return "Сетевые правила"
        case "refresh-mtproxy-config.service": return "Обновление конфигурации"
        case "refresh-mtproxy-config.timer": return "План обновления MTProxy"
        default: return id
        }
    }
    var isTimer: Bool { id.hasSuffix(".timer") }
    // CPUUsageNSec is cumulative. Across a restart or counter reset there is no rate.
    func cpuRate(previous: LinuxService?, elapsed: Double) -> Double? {
        guard let previous, id == previous.id, state == "active", previous.state == "active",
              let started, started == previous.started, mainPID == previous.mainPID,
              let a=previous.cpuNanoseconds, let b=cpuNanoseconds, b >= a, elapsed > 0 else {return nil}
        return (b-a)/1_000_000_000/elapsed*100
    }
    var statusLabel: String {
        if state == "failed" {return "Ошибка"}
        if isTimer && state == "active" {return "Запланировано"}
        if state == "active" && substate == "running" {return "Работает"}
        if state == "active" && substate == "exited" {return "Выполнена"}
        if state == "inactive" && kind == "oneshot" && result == "success" {return "Ожидает запуска"}
        if state == "inactive" {return "Неактивна"}
        return state ?? "Неизвестно"
    }
}

struct LinuxSnapshot: Codable, Sendable {
    let schema: Int
    let time: Double
    let uptime: Double
    let cores: Int?
    let cpu: Double?
    let memoryUsed: Double
    let memoryTotal: Double
    let swapUsed: Double
    let swapTotal: Double
    let diskUsed: Double
    let diskTotal: Double
    let diskAvailable: Double
    let netUp: Double?
    let netDown: Double?
    let services: [LinuxService]
    let statsState: String
    let stats: [String:Double]
    let loadAverage:[Double]?
    let psiSome:Double?
    let psiFull:Double?
    let oomKills:Int?
    let swapIn:Double?
    let swapOut:Double?
    let swappiness:Int?
    let tcpSockets:Int?
    let udpSockets:Int?
    var date: Date { Date(timeIntervalSince1970:time) }
    var memoryPercent: Double? { memoryTotal > 0 ? 100*memoryUsed/memoryTotal : nil }
    var swapPercent: Double? { swapTotal > 0 ? 100*swapUsed/swapTotal : nil }
    var diskPercent: Double? { diskTotal > 0 ? 100*diskUsed/diskTotal : nil }
    var point: LinuxPoint {
        LinuxPoint(time:time,cpu:cpu,memory:memoryPercent,swap:swapPercent,netDown:netDown,netUp:netUp)
    }
    static let statsKeys:Set<String>=["active_connections","total_connections","active_special_connections","total_special_connections","total_queries","total_dropped_connections"]
    static func decode(_ data:Data)throws->Self {
        let v=try JSONDecoder().decode(Self.self,from:data)
        guard v.schema==1,v.time>0,v.time.isFinite,v.uptime>=0,
              v.memoryTotal>0,(0...v.memoryTotal).contains(v.memoryUsed),
              v.swapTotal>=0,(0...v.swapTotal).contains(v.swapUsed),
              v.diskTotal>0,(0...v.diskTotal).contains(v.diskUsed),
              (0...v.diskTotal).contains(v.diskAvailable),
              v.services.count<=LinuxService.known.count,Set(v.services.map(\.id)).count==v.services.count,
              v.services.allSatisfy({LinuxService.known.contains($0.id)}),
              Set(v.stats.keys).isSubset(of:statsKeys),
              ["available","unavailable","unsupported","notRequested"].contains(v.statsState),
              v.point.valid else {throw SSHFailure.message("Некорректный ответ мониторинга Linux.")}
        return v
    }
}
struct LinuxPoint: Codable, Identifiable, Sendable {
    let time: Double
    let cpu: Double?
    let memory: Double?
    let swap: Double?
    let netDown: Double?
    let netUp: Double?
    var id:Double {time}
    var date:Date {Date(timeIntervalSince1970:time)}
    var valid:Bool {
        time.isFinite && time>0 &&
        [cpu,memory,swap].compactMap{$0}.allSatisfy{(0...100).contains($0)} &&
        [netDown,netUp].compactMap{$0}.allSatisfy{$0.isFinite && $0>=0}
    }
}
struct LinuxArchive: Codable, Sendable {
    let schema:Int
    let state:String
    let points:[LinuxPoint]
    static func decode(_ data:Data)throws->Self {
        let v=try JSONDecoder().decode(Self.self,from:data)
        guard v.schema==1, ["available","unavailable"].contains(v.state),v.points.count<=1200,
              v.points.allSatisfy(\.valid),Set(v.points.map(\.time)).count==v.points.count
        else {throw SSHFailure.message("Некорректный архив sysstat.")}
        return LinuxArchive(schema:1,state:v.state,points:v.points.sorted{$0.time<$1.time})
    }
}
struct LinuxObservation {
    let snapshot:LinuxSnapshot
    let receivedAt:Date
    let serviceCPU:[String:Double]
}
struct LinuxDiagnosticReport: Encodable {
    let schema=1
    let applicationVersion:String
    let createdAt:Date
    let current:LinuxSnapshot?
    let recent:[LinuxSnapshot]
    let archive:LinuxArchive?
}

extension SSHTransport {
    static func linuxSnapshot(_ config:SSHConfiguration, telegram:Bool) async throws -> LinuxSnapshot {
        let command = "exec /usr/bin/python3 -I -c " + shellQuote(linuxMonitorScript) + (telegram ? " telegram" : " linux")
        let data = try await Task.detached(priority:.utility) {
            try run(config,command:command,timeout:25)
        }.value
        return try LinuxSnapshot.decode(data)
    }
    static func linuxArchive(_ config:SSHConfiguration) async throws -> LinuxArchive {
        let command = "exec /usr/bin/python3 -I -c " + shellQuote(linuxMonitorScript) + " history"
        let data = try await Task.detached(priority:.utility) {
            try run(config,command:command,timeout:32)
        }.value
        return try LinuxArchive.decode(data)
    }
    static let linuxMonitorScript = #"""
"""Read-only, bounded host/service snapshot. No args/env/config/logs are exported."""
import datetime as dt
import http.client
import json
import math
import os
from pathlib import Path
import re
import subprocess
import sys
import time

UNITS = ("mtproxy.service", "tproxy-server.service", "caddy.service",
         "tproxy-firewall.service", "refresh-mtproxy-config.service",
         "refresh-mtproxy-config.timer")
PROPERTIES = ("Id", "LoadState", "ActiveState", "SubState", "Type", "Result",
              "MemoryCurrent", "CPUUsageNSec", "TasksCurrent", "NRestarts",
              "MainPID", "ActiveEnterTimestamp", "LastTriggerUSec", "NextElapseUSecRealtime")
STAT_KEYS = ("active_connections", "total_connections", "active_special_connections",
             "total_special_connections", "total_queries", "total_dropped_connections")
ENV = dict(os.environ, LC_ALL="C", TZ="UTC", SYSTEMD_COLORS="0", SYSTEMD_PAGER="")
MAX_U64 = 2**64-1

def num(v):
    try:
        x = float(v)
        return x if math.isfinite(x) and 0 <= x < MAX_U64 else None
    except (ValueError, TypeError, OverflowError):
        return None

def pct(v):
    x = num(v)
    return x if x is not None and x <= 100 else None

def text(v):
    # Only known systemd state/ISO date characters, never arbitrary output.
    return v if isinstance(v, str) and len(v) <= 64 and re.fullmatch(r"[a-zA-Z0-9_.:+ -]+", v) else None

def read(path):
    return Path(path).read_text()

def memory():
    values = {}
    for line in read("/proc/meminfo").splitlines():
        p = line.split()
        if p and p[0] in ("MemTotal:", "MemAvailable:", "SwapTotal:", "SwapFree:"):
            values[p[0][:-1]] = int(p[1])*1024
    return values

def cpu():
    return [int(x) for x in read("/proc/stat").splitlines()[0].split()[1:9]]

def net():
    # Aggregate non-loopback interfaces. Virtual/bridge devices can overlap.
    rows = {}
    for line in read("/proc/net/dev").splitlines()[2:]:
        name, sep, values = line.partition(":")
        if sep and name.strip() != "lo":
            p = values.split()
            rows[name.strip()] = (int(p[0]), int(p[8]))
    return rows

def net_delta(a,b,elapsed):
    if not a or set(a)!=set(b) or any(b[k][i]<a[k][i] for k in a for i in (0,1)):
        return None,None
    return tuple(sum(b[k][i]-a[k][i] for k in a)/elapsed for i in (0,1))

def units():
    try:
        p = subprocess.run(["/usr/bin/systemctl", "show", "--no-pager",
                            *[f"--property={k}" for k in PROPERTIES], *UNITS],
                           env=ENV, capture_output=True, text=True, timeout=4)
    except (OSError, subprocess.SubprocessError):
        return []
    out = []
    for group in p.stdout.split("\n\n"):
        d = dict(line.split("=",1) for line in group.splitlines() if "=" in line)
        name = d.get("Id")
        if name not in UNITS or d.get("LoadState") != "loaded":
            continue
        def state(k): return text(d.get(k))
        def number(k): return num(d.get(k))
        out.append(dict(id=name, state=state("ActiveState"), substate=state("SubState"),
                        kind=state("Type"), result=state("Result"), memoryBytes=number("MemoryCurrent"),
                        cpuNanoseconds=number("CPUUsageNSec"), tasks=number("TasksCurrent"),
                        restarts=number("NRestarts"), mainPID=number("MainPID"),
                        started=state("ActiveEnterTimestamp"), lastTrigger=state("LastTriggerUSec"),
                        nextTrigger=state("NextElapseUSecRealtime")))
    return out

def stats():
    # Never use env proxy, redirect, remote address, user secret, or raw response.
    c = http.client.HTTPConnection("127.0.0.1",2398,timeout=1)
    try:
        c.request("GET","/stats")
        r = c.getresponse()
        if r.status != 200: return "unavailable", {}
        raw = r.read(65537)
        if len(raw)>65536: return "unavailable", {}
        values = {}
        for line in raw.decode("utf-8","replace").splitlines():
            p=line.split()
            if len(p)==2 and p[0] in STAT_KEYS:
                v=num(p[1])
                if v is not None: values[p[0]]=v
        return ("available" if values else "unsupported"), values
    except (OSError, http.client.HTTPException):
        return "unavailable", {}
    finally:
        c.close()

def optional_read(path,convert):
    try: return convert(read(path))
    except (OSError,ValueError,TypeError,IndexError,KeyError): return None

def vm():
    return {p[0]:int(p[1]) for line in read("/proc/vmstat").splitlines()
            if len(p:=line.split())==2 and p[0] in ("pswpin","pswpout","oom_kill")}

def pressure():
    return optional_read("/proc/pressure/memory",lambda raw:{
        p[0]:float(next(x.split("=")[1] for x in p[1:] if x.startswith("avg10=")))
        for line in raw.splitlines() if (p:=line.split()) and p[0] in ("some","full")}) or {}

def sockets():
    result={}
    for path in ("/proc/net/sockstat","/proc/net/sockstat6"):
        try:
            for line in read(path).splitlines():
                p=line.split()
                proto=p[0].rstrip(":").rstrip("6")
                if proto in ("TCP","UDP") and "inuse" in p:
                    result[proto]=result.get(proto,0)+int(p[p.index("inuse")+1])
        except (OSError,ValueError,IndexError): pass
    return result

def snapshot(telegram):
    start=time.monotonic()
    c0,n0=cpu(),net()
    v0=vm()
    time.sleep(1)
    c1,n1=cpu(),net()
    v1=vm()
    elapsed=time.monotonic()-start
    captured=time.time()
    d=[b-a for a,b in zip(c0,c1)]
    busy=(100*sum(d[i] for i in (0,1,2,5,6))/sum(d)) if len(d)==8 and min(d)>=0 and sum(d)>0 else None
    down,up=net_delta(n0,n1,elapsed)
    m=memory()
    f=os.statvfs("/")
    total=f.f_blocks*f.f_frsize
    used=(f.f_blocks-f.f_bfree)*f.f_frsize
    swap_used=m["SwapTotal"]-m["SwapFree"]
    mem_used=m["MemTotal"]-m["MemAvailable"]
    state,counters=stats() if telegram else ("notRequested", {})
    psi=pressure()
    sock=sockets()
    def swap_rate(key):
        if key in v0 and key in v1 and v1[key]>=v0[key]:
            return (v1[key]-v0[key])*os.sysconf("SC_PAGE_SIZE")/elapsed
        return None
    return dict(schema=1, time=captured, uptime=float(read("/proc/uptime").split()[0]),
                cores=os.cpu_count(), cpu=busy, memoryUsed=mem_used, memoryTotal=m["MemTotal"],
                swapUsed=swap_used, swapTotal=m["SwapTotal"], diskUsed=used, diskTotal=total,
                diskAvailable=f.f_bavail*f.f_frsize, netUp=up, netDown=down,
                services=units(), statsState=state, stats=counters,
                loadAverage=optional_read("/proc/loadavg",lambda raw:[float(x) for x in raw.split()[:3]]),
                psiSome=psi.get("some"),psiFull=psi.get("full"),oomKills=v1.get("oom_kill"),
                swapIn=swap_rate("pswpin"),swapOut=swap_rate("pswpout"),
                swappiness=optional_read("/proc/sys/vm/swappiness",int),
                tcpSockets=sock.get("TCP"),udpSockets=sock.get("UDP"))

def archive_rows(raw):
    for host in raw.get("sysstat",{}).get("hosts",[])[:1]:
        for row in host.get("statistics",[]):
            ts=row.get("timestamp",{})
            try:
                # sadf default timestamp is UTC (not -T/-t).
                if ts.get("utc") not in (None,1,"1",True): continue
                stamp=dt.datetime.fromisoformat(ts["date"]+"T"+ts["time"]).replace(tzinfo=dt.timezone.utc).timestamp()
            except (ValueError,KeyError,TypeError):
                continue
            c=next((x for x in row.get("cpu-load",[]) if str(x.get("cpu"))=="all"),{})
            idle=pct(c.get("idle")); wait=pct(c.get("iowait")); steal=pct(c.get("steal"))
            busy=max(0,100-idle-wait-steal) if None not in (idle,wait,steal) else None
            m=row.get("memory",{})
            s=row.get("swap-memory",row.get("swap",row.get("swap-use",m)))
            net=row.get("network",{}).get("net-dev",[])
            interfaces=[x for x in net if x.get("iface") not in ("lo",None)]
            def network(k):
                vals=[num(x.get(k)) for x in interfaces]
                return sum(vals)*1024 if vals and all(v is not None for v in vals) else None
            vals=dict(time=stamp,cpu=busy,memory=pct(m.get("memused-percent")),
                      swap=pct(s.get("swpused-percent",s.get("swapused-percent",s.get("used-percent")))),
                      netDown=network("rxkB"),netUp=network("txkB"))
            if any(v is not None for k,v in vals.items() if k!="time"): yield vals

def history():
    p=Path("/var/log/sysstat")
    points={}
    now=time.time()
    try:
        files=sorted((f for f in p.iterdir() if re.fullmatch(r"sa(?:[0-9]{2}|[0-9]{8})",f.name)
                      and not f.is_symlink() and f.is_file() and f.stat().st_size<=20_000_000),
                     key=lambda f:f.stat().st_mtime,reverse=True)[:8]
    except OSError:
        files=[]
    deadline=time.monotonic()+15
    for f in files:
        if time.monotonic()>=deadline: break
        try:
            r=subprocess.run(["/usr/bin/sadf","-j",str(f),"--","-u","-r","-S","-n","DEV"],
                             env=ENV,capture_output=True,timeout=min(3,max(.1,deadline-time.monotonic())))
            if r.returncode!=0 or len(r.stdout)>8_000_000: continue
            for point in archive_rows(json.loads(r.stdout)):
                if now-7*86400 <= point["time"] <= now+60: points[point["time"]]=point
        except (OSError,ValueError,TypeError,KeyError,AttributeError,subprocess.SubprocessError):
            continue
    rows=[points[x] for x in sorted(points)]
    # Uniformly thin over the requested week, preserving endpoints.
    if len(rows)>1200: rows=[rows[round(i*(len(rows)-1)/1199)] for i in range(1200)]
    return dict(schema=1,state="available" if rows else "unavailable",points=rows)

if __name__=="__main__":
    mode=sys.argv[1] if len(sys.argv)>1 else "linux"
    print(json.dumps(history() if mode=="history" else snapshot(mode=="telegram"),allow_nan=False,separators=(",",":")))
"""#
}

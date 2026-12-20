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

import os, json, pathlib, time, subprocess
P = pathlib.Path
def numeric(path, wanted):
    out = {}
    for line in P(path).read_text().splitlines():
        parts = line.replace(":", " ", 1).split()
        if len(parts) >= 2 and parts[0] in wanted:
            out[parts[0]] = int(parts[1])
    return out
vmkeys = ("pswpin", "pswpout")
a = numeric("/proc/vmstat", vmkeys)
start = time.monotonic()
time.sleep(1.5)
b = numeric("/proc/vmstat", vmkeys)
elapsed = time.monotonic() - start
page = os.sysconf("SC_PAGE_SIZE")
def rate(k):
    if k not in a or k not in b or b[k] < a[k]:
        return None
    return (b[k]-a[k])*page/elapsed
mem = numeric("/proc/meminfo", ("MemTotal","MemAvailable","SwapTotal","SwapFree","SwapCached"))
swaps = []
for line in P("/proc/swaps").read_text().splitlines()[1:]:
    f = line.split()
    if len(f) == 5:
        swaps.append(dict(path=f[0], kind=f[1], sizeKiB=int(f[2]), usedKiB=int(f[3]), priority=int(f[4])))
psi = {}
try:
    for row in P("/proc/pressure/memory").read_text().splitlines():
        f = row.split()
        psi[f[0]] = float(next(x.split("=")[1] for x in f[1:] if x.startswith("avg10=")))
except (OSError,ValueError,StopIteration):
    pass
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
        processes.append(dict(pid=int(p.name),name=name,rssKiB=value("VmRSS"),swapKiB=value("VmSwap"),threads=value("Threads")))
    except (OSError,ValueError,IndexError):
        pass
# Include both services even if not among top processes. No cmdline/env.
top = sorted(processes,key=lambda p:p["rssKiB"],reverse=True)[:12]
top += sorted(processes,key=lambda p:p["swapKiB"] or 0,reverse=True)[:8]
top += [p for p in processes if p["name"].lower().startswith(("xray","x-ui","3x-ui"))][:20]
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
print(json.dumps(dict(schema=1,mem=mem,swaps=swaps,swapIn=rate("pswpin"),swapOut=rate("pswpout"),psiSome=psi.get("some"),psiFull=psi.get("full"),swappiness=swappiness,processes=top,helperReady=helper,unitState=state,unitResult=unitresult)))

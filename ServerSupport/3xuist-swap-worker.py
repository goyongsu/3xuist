#!/usr/bin/python3
"""Root-owned helper for one existing /swapfile on Ubuntu/systemd.

No user input, no arbitrary commands, no automatic schedule. Never creates
or resizes swap; refuses partitions, zram, multiple files and missing PSI.
"""
import os
import pathlib
import stat
import subprocess
import sys
import time

SWAP = pathlib.Path("/swapfile")
MARKER = pathlib.Path("/run/3xuist-swap-reset/restore")
SWAPOFF = "/usr/sbin/swapoff"
SWAPON = "/usr/sbin/swapon"

def read_mem():
    data = {}
    for line in pathlib.Path("/proc/meminfo").read_text().splitlines():
        key, value = line.split(":", 1)
        if key in ("MemTotal", "MemAvailable", "SwapTotal", "SwapFree"):
            data[key] = int(value.split()[0])
    return data

def read_swaps():
    return [line.split() for line in pathlib.Path("/proc/swaps").read_text().splitlines()[1:] if line.strip()]

def pressure():
    result = {}
    for line in pathlib.Path("/proc/pressure/memory").read_text().splitlines():
        parts = line.split()
        result[parts[0]] = float(next(x.split("=")[1] for x in parts[1:] if x.startswith("avg10=")))
    return result

def counters():
    values = dict(line.split() for line in pathlib.Path("/proc/vmstat").read_text().splitlines())
    return int(values["pswpin"]), int(values["pswpout"])

def verify_file():
    info = SWAP.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_uid != 0 or info.st_mode & 0o077:
        raise RuntimeError("Unsupported /swapfile ownership, type or permissions")
    if info.st_nlink != 1:
        raise RuntimeError("Unexpected /swapfile link count")

def check_preflight(mem, swaps, psi, quiet):
    if len(swaps) != 1 or len(swaps[0]) != 5 or swaps[0][0:2] != [str(SWAP), "file"] or swaps[0][4] != "-2":
        raise RuntimeError("Only one active /swapfile is supported")
    total, avail, swap_total, swap_free = (mem[k] for k in ("MemTotal", "MemAvailable", "SwapTotal", "SwapFree"))
    if not (total > 0 and 0 <= avail <= total and 0 <= swap_free <= swap_total and swap_total > 0):
        raise RuntimeError("Invalid memory counters")
    used = swap_total - swap_free
    if used <= 0:
        raise RuntimeError("Swap is already empty")
    if int(swaps[0][2]) != swap_total or int(swaps[0][3]) < 0:
        raise RuntimeError("Inconsistent swap counters")
    reserve = max(256 * 1024, (total + 3) // 4)
    if avail < used + reserve:
        raise RuntimeError(f"Insufficient RAM: available {avail} KiB, required {used + reserve} KiB")
    some, full = psi.get("some"), psi.get("full")
    if not quiet or some is None or full is None or not (0 <= some <= 0.5 and 0 <= full <= 0.1):
        raise RuntimeError("Active swap I/O or memory pressure; retry later")

def active():
    return any(row[0] == str(SWAP) for row in read_swaps())

def restore():
    if not MARKER.exists():
        return
    verify_file()
    if not active():
        # Restore the same default priority used by the supported /swapfile.
        subprocess.run([SWAPON, str(SWAP)], check=True)
    if not active():
        raise RuntimeError("CRITICAL: swap activation not confirmed")
    MARKER.unlink()
    print("Swap active; recovery marker cleared", flush=True)

def reset():
    if MARKER.exists():
        raise RuntimeError("Previous reset requires recovery")
    verify_file()
    before = counters()
    time.sleep(2)
    after = counters()
    rows = read_swaps()
    check_preflight(read_mem(), rows, pressure(), before == after)
    # Re-check all guards before making a change. Future memory demand is
    # inherently unpredictable; this is conservative, not a guarantee.
    verify_file()
    check_preflight(read_mem(), read_swaps(), pressure(), counters() == after)
    with MARKER.open("x") as f:
        f.write("restore /swapfile\n")
        f.flush()
        os.fsync(f.fileno())
    try:
        print("Preflight passed; cycling /swapfile", flush=True)
        subprocess.run([SWAPOFF, str(SWAP)], check=True)
    finally:
        restore()
    if not active():
        raise RuntimeError("Swap not active after reset")
    print("Swap reset finished", flush=True)

def main():
    if os.geteuid() != 0 or len(sys.argv) != 2 or sys.argv[1] not in ("reset", "restore"):
        raise SystemExit("Root systemd service only")
    os.umask(0o077)
    try:
        (reset if sys.argv[1] == "reset" else restore)()
    except Exception as exc:
        print(f"3xuist guard: {exc}", file=sys.stderr, flush=True)
        raise SystemExit(1)

if __name__ == "__main__":
    main()

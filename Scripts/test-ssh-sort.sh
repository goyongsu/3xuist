#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
WORK="$(mktemp -d "${TMPDIR:-/tmp}/3xuist-ssh-sort.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
PYTHONDONTWRITEBYTECODE=1 python3 Tests/test_swap_guard.py
xcrun swiftc -swift-version 5 Sources/SSHDiagnostics.swift Sources/ClientOrdering.swift Tests/SSHSortSmoke.swift -o "$WORK/ssh-sort-smoke"
"$WORK/ssh-sort-smoke"
xcrun swiftc -swift-version 5 Sources/Models.swift Sources/SSHDiagnostics.swift Sources/LinuxMonitor.swift Sources/LoadReport.swift Tests/LoadReportSmoke.swift -o "$WORK/load-report-smoke"
"$WORK/load-report-smoke"
PYTHONDONTWRITEBYTECODE=1 python3 Tests/test_linux_monitor.py
xcrun swiftc -swift-version 5 Sources/Models.swift Sources/SSHDiagnostics.swift Sources/LinuxMonitor.swift Tests/LinuxMonitorSmoke.swift -o "$WORK/linux-monitor-smoke"
"$WORK/linux-monitor-smoke"
PYTHONDONTWRITEBYTECODE=1 python3 Tests/test_system_updates.py
xcrun swiftc -swift-version 5 Sources/SSHDiagnostics.swift Sources/SystemUpdates.swift Tests/SystemUpdatesSmoke.swift -o "$WORK/system-updates-smoke"
"$WORK/system-updates-smoke"

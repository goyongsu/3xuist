#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
WORK="$(mktemp -d "${TMPDIR:-/tmp}/3xuist-app-update.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
xcrun swiftc -swift-version 5 Sources/AppReleaseService.swift Sources/AppUpdateDownload.swift Tests/AppUpdateSmoke.swift -o "$WORK/app-update-smoke"
"$WORK/app-update-smoke"

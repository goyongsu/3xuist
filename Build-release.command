#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
./Scripts/build-release.sh
open dist

#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if ! xcodebuild -version >/dev/null 2>&1; then
  echo "Установите Xcode и выполните xcode-select --switch /Applications/Xcode.app/Contents/Developer"
  exit 1
fi
echo "Сборка 3xuist для текущего Mac..."
xcodebuild -project 3xuist.xcodeproj -scheme 3xuist -configuration Debug -derivedDataPath "$PWD/.build" -destination 'platform=macOS' CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=YES build
APP="$PWD/.build/Build/Products/Debug/3xuist.app"
test -d "$APP"
echo "Готово: $APP"
open "$APP"

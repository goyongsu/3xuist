#!/bin/bash
# Builds one Universal macOS app and packages it without losing its resources.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
VERSION="$(tr -d '\r\n' < VERSION)"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[a-zA-Z0-9.-]+)?$ ]]; then
  echo "Invalid VERSION: $VERSION" >&2; exit 1
fi
if [[ "$(uname -s)" != Darwin ]] || ! xcodebuild -version >/dev/null 2>&1; then
  echo "Release build requires macOS and full Xcode (not just Command Line Tools)." >&2; exit 1
fi
xcodebuild -version
python3 Tests/check_project.py
if [[ "${GITHUB_REF_TYPE:-}" == tag && "${GITHUB_REF_NAME:-}" != "v$VERSION" ]]; then
  echo "Tag does not match VERSION (expected v$VERSION)." >&2; exit 1
fi
DERIVED="$ROOT/.build-release"
DIST="$ROOT/dist"
mkdir -p "$DIST"
echo "Building 3xuist $VERSION · Universal (arm64 + x86_64)"
xcodebuild \
  -project 3xuist.xcodeproj \
  -scheme 3xuist \
  -configuration Release \
  -derivedDataPath "$DERIVED" \
  -destination 'generic/platform=macOS' \
  ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- \
  CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=YES \
  build
APP="$DERIVED/Build/Products/Release/3xuist.app"
test -d "$APP"
PLIST="$APP/Contents/Info.plist"
SHORT_VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$PLIST")"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$PLIST")"
EXECUTABLE="$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$PLIST")"
[[ "$SHORT_VERSION" == "${VERSION%%-*}" ]] || { echo "Bundle/version mismatch." >&2; exit 1; }
[[ "$BUNDLE_ID" == ru.koensu.3xuist ]] || { echo "Unexpected bundle identifier." >&2; exit 1; }
BIN="$APP/Contents/MacOS/$EXECUTABLE"
# Xcode 26 lipo expects the input file before -verify_arch.
xcrun lipo "$BIN" -archs
xcrun lipo "$BIN" -verify_arch arm64 x86_64
/usr/bin/codesign --verify --deep --strict --verbose=2 "$APP"
ASSET="3xuist-$VERSION-macOS-universal.zip"
# Overwrite only this generated asset and checksum.
rm -f -- "$DIST/$ASSET" "$DIST/$ASSET.sha256"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP" "$DIST/$ASSET"
(cd "$DIST" && /usr/bin/shasum -a 256 "$ASSET" > "$ASSET.sha256" && /usr/bin/shasum -a 256 -c "$ASSET.sha256")
echo "Release asset: $DIST/$ASSET"
echo "SHA256: $DIST/$ASSET.sha256"
echo "The app is ad-hoc signed, not Developer ID signed or notarized."

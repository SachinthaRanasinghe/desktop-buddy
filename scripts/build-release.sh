#!/bin/zsh
# Builds a Release copy of Desktop Buddy and zips it into dist/.
#
# By default the app is signed "to run locally" (ad-hoc). To ship to other Macs without
# Gatekeeper warnings, set DEVELOPER_ID to your "Developer ID Application: ..." identity
# and notarize the zip afterwards (see docs/DISTRIBUTION.md).
set -euo pipefail
cd "$(dirname "$0")/.."

xcodegen generate -q
SIGN_ARGS=(CODE_SIGN_IDENTITY="-")
if [[ -n "${DEVELOPER_ID:-}" ]]; then
  SIGN_ARGS=(CODE_SIGN_IDENTITY="$DEVELOPER_ID" CODE_SIGN_STYLE=Manual OTHER_CODE_SIGN_FLAGS="--timestamp --options=runtime")
fi

xcodebuild -project DesktopBuddy.xcodeproj -scheme DesktopBuddy -configuration Release \
  -derivedDataPath build/release -destination 'platform=macOS,arch=arm64' \
  "${SIGN_ARGS[@]}" clean build | grep -E "error|warning: |BUILD" || true

APP="build/release/Build/Products/Release/Desktop Buddy.app"
[[ -d "$APP" ]] || { echo "Build failed"; exit 1; }
codesign --verify --deep --strict "$APP"

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
mkdir -p dist
ZIP="dist/DesktopBuddy-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "Built $ZIP"

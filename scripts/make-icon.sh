#!/bin/zsh
# Regenerates DesktopBuddy/Resources/Assets.xcassets/AppIcon.appiconset from the robot model.
set -euo pipefail
cd "$(dirname "$0")/.."
SRC=DesktopBuddy
TMP=$(mktemp -d)
swiftc -swift-version 6 -default-isolation MainActor scripts/render-icon/main.swift \
  $SRC/Character/Rendering/*.swift $SRC/Character/Expressions/*.swift -o "$TMP/render-icon"
"$TMP/render-icon" "$TMP/icon-1024.png"

SET=$SRC/Resources/Assets.xcassets/AppIcon.appiconset
mkdir -p "$SET"
images=""
for size in 16 32 128 256 512; do
  for scale in 1 2; do
    px=$((size * scale))
    name="icon_${size}x${size}@${scale}x.png"
    sips -z $px $px "$TMP/icon-1024.png" --out "$SET/$name" >/dev/null
    images+="{\"filename\":\"$name\",\"idiom\":\"mac\",\"scale\":\"${scale}x\",\"size\":\"${size}x${size}\"},"
  done
done
echo "{\"images\":[${images%,}],\"info\":{\"author\":\"xcode\",\"version\":1}}" > "$SET/Contents.json"
echo '{"info":{"author":"xcode","version":1}}' > $SRC/Resources/Assets.xcassets/Contents.json
cp "$TMP/icon-1024.png" docs/icon.png
rm -rf "$TMP"
echo "Icon written to $SET"

#!/bin/zsh
# Builds the iPhone app and installs it again. With a free Apple account the app works for 7 days after this.
# The iPhone must be unlocked and on the same Wi-Fi (or connected with a cable).
set -e
cd "${0:A:h}/.."
app=dev.desktopbuddy.BimoMobile
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT

xcrun devicectl list devices --json-output "$out/devices.json" >/dev/null
device=$(python3 - "$out/devices.json" <<'P'
import json, sys
found = [d for d in json.load(open(sys.argv[1]))["result"]["devices"] if d.get("hardwareProperties", {}).get("deviceType") == "iPhone" and d.get("connectionProperties", {}).get("pairingState") == "paired"]
print(found[0]["hardwareProperties"]["udid"] if found else "")
P
)
[[ -n $device ]] || { echo "No iPhone found. Unlock it and connect it to this Mac."; exit 1; }

# Xcode goes on using a permission until it has run out. Put the old one aside, so it asks Apple for a new one.
kept=()
for profile in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"/*.mobileprovision(N); do
  if security cms -D -i "$profile" 2>/dev/null | grep -q "\.$app</string>"; then mv "$profile" "$out/"; kept+=("$profile"); fi
done
putBack() { for profile in $kept; do [[ -e $profile ]] || cp "$out/${profile:t}" "$profile"; done; }

command -v xcodegen >/dev/null && xcodegen generate >/dev/null
echo "Building…"
if ! xcodebuild -project DesktopBuddy.xcodeproj -scheme BimoMobile -derivedDataPath build/ios -destination "platform=iOS,id=$device" \
    -destination-timeout 60 -allowProvisioningUpdates build > "$out/build.log" 2>&1; then
  putBack; grep -E 'error:' "$out/build.log" | sort -u | head; echo "The app could not be built. The one on the iPhone was not changed."; exit 1
fi
echo "Installing…"
xcrun devicectl device install app --device "$device" build/ios/Build/Products/Debug-iphoneos/Bimo.app > "$out/install.log" 2>&1 \
  || { tail -3 "$out/install.log"; echo "The app could not be installed. Is the iPhone unlocked?"; exit 1; }
until=$(security cms -D -i build/ios/Build/Products/Debug-iphoneos/Bimo.app/embedded.mobileprovision 2>/dev/null | plutil -extract ExpirationDate raw -)
echo "Done. Bimo on the iPhone works until $(date -j -u -f %Y-%m-%dT%H:%M:%SZ "$until" +%s | xargs -I{} date -r {} '+%A, %B %d, %H:%M')."

#!/bin/bash
# Build only. Never register the helper, install a HAL plug-in, or open the app.
set -euo pipefail
cd "$(dirname "$0")"
[[ "$(uname -m)" == arm64 && "${ARCHS:-arm64}" == arm64 ]] || exit 1
identity="Developer ID Application: Haolin Fei (Q9MD524YL5)"
swift build -c release --arch arm64
bin=$(swift build -c release --arch arm64 --show-bin-path)
stage=$(mktemp -d .build/assemble.XXXXXX)
trap 'rm -rf -- "$stage"' EXIT
contents="$stage/VibeBridge.app/Contents"
mkdir -p "$contents"/{MacOS,Library/LaunchDaemons,Resources}
cp "$bin/VibeBridge" "$bin/VibeBridgeHelper" "$contents/MacOS/"
cp ../LICENSE THIRD_PARTY_NOTICES.md "$contents/Resources/"
cat > "$contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>VibeBridge</string>
  <key>CFBundleIdentifier</key><string>com.vibebridge.app</string>
  <key>CFBundleName</key><string>VibeBridge</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>27.0</string>
  <key>LSUIElement</key><true/>
  <key>NSBluetoothAlwaysUsageDescription</key><string>Connect to Soundcore Work and stream its microphone when you request it.</string>
  <key>NSBluetoothPeripheralUsageDescription</key><string>Connect to Soundcore Work.</string>
</dict></plist>
PLIST
daemon="$contents/Library/LaunchDaemons/com.vibebridge.helper.plist"
cat > "$daemon" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>Label</key><string>com.vibebridge.helper</string>
  <key>BundleProgram</key><string>Contents/MacOS/VibeBridgeHelper</string>
  <key>MachServices</key><dict><key>com.vibebridge.helper</key><true/></dict>
  <key>AssociatedBundleIdentifiers</key><array><string>com.vibebridge.app</string></array>
</dict></plist>
PLIST
plutil -lint "$contents/Info.plist" "$daemon" PrivilegedHelper/Info.plist
codesign --force --options runtime --timestamp=none --sign "$identity" --identifier com.vibebridge.helper "$contents/MacOS/VibeBridgeHelper"
codesign --force --options runtime --timestamp=none --sign "$identity" "$stage/VibeBridge.app"
codesign --verify --strict -R='identifier "com.vibebridge.helper" and anchor apple generic and certificate leaf[subject.OU] = "Q9MD524YL5"' "$contents/MacOS/VibeBridgeHelper"
codesign --verify --deep --strict -R='identifier "com.vibebridge.app" and anchor apple generic and certificate leaf[subject.OU] = "Q9MD524YL5"' "$stage/VibeBridge.app"
for file in "$contents"/MacOS/*; do
    [[ "$(lipo -archs "$file")" == arm64 ]]
done
if [[ -e VibeBridge.app ]]; then mv VibeBridge.app "$stage/previous.app"; fi
mv "$stage/VibeBridge.app" .
echo "Verified signed development bundle: $PWD/VibeBridge.app"

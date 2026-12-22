#!/bin/bash
# Optional, separate GPL driver for local testing. Does not touch /Library.
set -euo pipefail
cd "$(dirname "$0")"
[[ "$(uname -m)" == arm64 && "${ARCHS:-arm64}" == arm64 ]] || exit 1
ref=ffcb74433fbcf8c8ca5c736677c1a4864384dc09
identity="Developer ID Application: Haolin Fei (Q9MD524YL5)"
mkdir -p AudioDriver
dest="$PWD/AudioDriver"
work=$(mktemp -d "$dest/build.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
src="$work/BlackHole"
git init --quiet "$src"
git -C "$src" fetch --quiet --depth=1 https://github.com/ExistentialAudio/BlackHole.git "$ref"
git -C "$src" checkout --quiet --detach FETCH_HEAD
[[ "$(git -C "$src" rev-parse HEAD)" == "$ref" ]]
# Keep the original sources and license alongside the resulting HAL bundle.
git -C "$src" archive --format=tar.gz --prefix=BlackHole/ HEAD > "$work/BlackHole-source.tar.gz"
xcodebuild -project "$src/BlackHole.xcodeproj" -scheme BlackHole -configuration Release \
    -derivedDataPath "$work/DerivedData" ARCHS=arm64 ONLY_ACTIVE_ARCH=NO MACOSX_DEPLOYMENT_TARGET=27.0 \
    PRODUCT_BUNDLE_IDENTIFIER=com.vibebridge.audio PRODUCT_NAME=VibeBridgeAudio \
    'GCC_PREPROCESSOR_DEFINITIONS=$(inherited) kDriver_Name=\"VibeBridge\" kPlugIn_BundleID=\"com.vibebridge.audio\" kHas_Driver_Name_Format=false kDevice_Name=\"VibeBridge\" kDevice2_Name=\"VibeBridgeMirror\" kManufacturer_Name=\"VibeBridge\" kNumber_Of_Channels=2' \
    CODE_SIGNING_ALLOWED=NO -quiet build
driver=VibeBridgeAudio.driver
bundle="$work/DerivedData/Build/Products/Release/$driver"
codesign --force --timestamp=none --sign "$identity" "$bundle"
codesign --verify --strict -R='identifier "com.vibebridge.audio" and certificate leaf[subject.OU] = "Q9MD524YL5"' "$bundle"
[[ "$(lipo -archs "$bundle/Contents/MacOS/VibeBridgeAudio")" == arm64 ]]
if [[ -e "$dest/$driver" ]]; then mv "$dest/$driver" "$work/previous.driver"; fi
mv "$bundle" "$dest/"
mv "$work/BlackHole-source.tar.gz" "$dest/"
echo "Built $dest/$driver"

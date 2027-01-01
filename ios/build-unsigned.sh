#!/usr/bin/env bash
# Run from a checkout on macOS with Xcode. No certificates are required.
set -euo pipefail
cd "$(dirname "$0")/.."
output="$PWD/build"
mkdir -p "$output"
stage=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/s60-build.XXXXXXXX")
xcodebuild -project ios/DepthProbe.xcodeproj -scheme DepthProbe \
  -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath "$stage/DerivedData" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=NO build

app="$stage/DerivedData/Build/Products/Release-iphoneos/DepthProbe.app"
test -x "$app/DepthProbe"
plutil -lint "$app/Info.plist"
test "$(plutil -extract CFBundleExecutable raw -o - "$app/Info.plist")" = DepthProbe
test -n "$(plutil -extract NSCameraUsageDescription raw -o - "$app/Info.plist")"
test ! -f "$app/embedded.mobileprovision"
xcrun lipo "$app/DepthProbe" -verify_arch arm64
xcrun vtool -show-build "$app/DepthProbe" | tee "$stage/binary.txt"
grep -Eiq 'platform[[:space:]]+IOS[[:space:]]*$' "$stage/binary.txt"
mkdir "$stage/Payload"
ditto "$app" "$stage/Payload/DepthProbe.app"
ditto -c -k --keepParent --norsrc "$stage/Payload" "$stage/DepthProbe-unsigned.ipa"
unzip -tq "$stage/DepthProbe-unsigned.ipa"
unzip -Z1 "$stage/DepthProbe-unsigned.ipa" | grep -Fx 'Payload/DepthProbe.app/DepthProbe'
cp "$stage/DepthProbe-unsigned.ipa" "$output/"
cd "$output"
shasum -a 256 DepthProbe-unsigned.ipa | tee SHA256SUMS.txt

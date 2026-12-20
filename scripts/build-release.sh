#!/bin/bash
set -euo pipefail
version=$(/usr/bin/awk '/MARKETING_VERSION = 202/ {gsub(/;/, "", $3); print $3; exit}' ClashX.xcodeproj/project.pbxproj)
if [[ "${GITHUB_REF_TYPE:-}" == tag ]]; then test "$GITHUB_REF_NAME" = "$version"; fi
output="$RUNNER_TEMP/ClashX-build"
app="$output/Build/Products/Release/ClashX.app"
xcodebuild -workspace ClashX.xcworkspace -scheme ClashX -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$output" \
  ARCHS="x86_64 arm64" ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  DEVELOPMENT_TEAM="" CURRENT_PROJECT_VERSION="$GITHUB_RUN_NUMBER" MACOSX_DEPLOYMENT_TARGET=12.0 \
  ENABLE_USER_SCRIPT_SANDBOXING=NO -quiet build 2>&1 | tee "$RUNNER_TEMP/build.log" || {
    grep -E 'error:|Undefined symbols|fatal:|failed|not found' "$RUNNER_TEMP/build.log" |cut -c1-300 |head -50 || true
    tail -12 "$RUNNER_TEMP/build.log"|cut -c1-300
    exit 1
  }
helper="$app/Contents/Library/LaunchServices/com.west2online.ClashX.ProxyConfigHelper"
test -s "$app/Contents/Resources/Country.mmdb.gz"
test -s "$app/Contents/Resources/dashboard/index.html"
for file in "$helper" "$app/Contents/MacOS/ClashX"; do
  lipo "$file" -verify_arch x86_64 arm64
done
mkdir -p "$app/Contents/Helpers"
cp "$RUNNER_TEMP/tunnel/sing-box" "$app/Contents/Helpers/sing-box"
cp "$RUNNER_TEMP/tunnel/sing-box-LICENSE" "$app/Contents/Resources/"
cp LICENSE "$app/Contents/Resources/ClashX-LICENSE"
codesign --force -s - "$helper"
codesign --force --deep -s - "$app"
codesign --verify --deep --strict --verbose=2 "$app"
test "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = "$version"
python3 -m pip install --disable-pip-version-check --only-binary=:all: --require-hashes \
  --target "$output/layout" -r scripts/dmg-requirements.txt
swiftc scripts/dmg-background.swift -o "$output/draw"
"$output/draw" 1 "$output/normal.tiff"
"$output/draw" 2 "$output/retina.tiff"
mkdir "$output/staging"
tiffutil -cathidpicheck "$output/normal.tiff" "$output/retina.tiff" -out "$output/staging/.background.tiff"
ditto "$app" "$output/staging/ClashX.app"
ln -s /Applications "$output/staging/Applications"
# Automatic APFS sizing can run out of room while copying the universal core.
# Set an explicit HFS+ volume size, then compress only occupied blocks.
du -sh "$output/staging"
df -h "$output"
hdiutil create -size 320m -fs HFS+ -volname "ClashX $version" "$output/volume.dmg"
mkdir "$output/mount"
hdiutil attach -nobrowse -noautoopen -mountpoint "$output/mount" "$output/volume.dmg"
trap 'hdiutil detach "$output/mount" || true' EXIT
ditto "$output/staging" "$output/mount"
PYTHONPATH="$output/layout" python3 scripts/dmg-layout.py "$output/mount"
cmp "$app/Contents/Helpers/sing-box" "$output/mount/ClashX.app/Contents/Helpers/sing-box"
codesign --verify --deep --strict "$output/mount/ClashX.app"
hdiutil detach "$output/mount"
trap - EXIT
hdiutil convert "$output/volume.dmg" -format UDZO -o "ClashX.$version.dmg"
hdiutil verify "ClashX.$version.dmg"
shasum -a 256 "ClashX.$version.dmg"

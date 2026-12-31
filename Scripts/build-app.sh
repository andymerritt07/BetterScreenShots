#!/bin/bash
# Builds dist/BetterScreenShots.app.
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/env.sh
swift build -c release --product BetterScreenShots
if [ ! -f Resources/AppIcon.icns ]; then
  mkdir -p .build/icon/AppIcon.iconset
  swift Scripts/make-icon.swift .build/icon/AppIcon.iconset
  iconutil -c icns .build/icon/AppIcon.iconset -o Resources/AppIcon.icns
fi
# APP and BUNDLE_ID can be set to build a separate copy for testing.
APP="${APP:-dist/BetterScreenShots.app}"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/BetterScreenShots "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
if [ -n "${BUNDLE_ID:-}" ]; then
  plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$APP/Contents/Info.plist"
  plutil -replace CFBundleName -string "BSS Test" "$APP/Contents/Info.plist"
  plutil -replace CFBundleDisplayName -string "BSS Test" "$APP/Contents/Info.plist"
fi
# A steady signature lets macOS keep the Screen Recording permission between builds. Uses SIGN_IDENTITY,
# else the local certificate if this Mac has it, else no certificate (then macOS asks again after each build).
if [ -z "${SIGN_IDENTITY:-}" ]; then
  SIGN_IDENTITY=$(security find-identity -p codesigning | awk '/"BetterScreenShots Local Signing"/ { print $2; exit }')
fi
codesign --force --sign "${SIGN_IDENTITY:--}" "$APP"
echo "Built $APP"

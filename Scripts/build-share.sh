#!/bin/bash
# Builds .build/share/BetterScreenShots.zip for other people: Apple and Intel Macs, no personal certificate,
# no paths from this Mac. Never touches dist, which holds your own copy.
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/env.sh
OUT=.build/share
APP="$OUT/BetterScreenShots.app"
rm -rf "$OUT"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
for arch in arm64 x86_64; do
  swift build -c release --product BetterScreenShots --triple "$arch-apple-macosx26.0" --scratch-path ".build/share-$arch" \
    -Xswiftc -file-prefix-map -Xswiftc "$PWD=." > "$OUT/$arch.log" 2>&1 &
  pids+=($!)
done
for p in "${pids[@]}"; do wait "$p" || { tail -20 "$OUT"/*.log; exit 1; }; done
lipo -create .build/share-arm64/release/BetterScreenShots .build/share-x86_64/release/BetterScreenShots -output "$APP/Contents/MacOS/BetterScreenShots"
# Debug symbols hold build paths.
strip -S "$APP/Contents/MacOS/BetterScreenShots"
cp Resources/Info.plist "$APP/Contents/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
codesign --force --sign - "$APP"
ditto -c -k --norsrc --noextattr --keepParent "$APP" "$OUT/BetterScreenShots.zip"
echo "Built $OUT/BetterScreenShots.zip"

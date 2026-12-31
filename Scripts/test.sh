#!/bin/bash
# Runs the core tests, optimized (the stitching tests are slow otherwise).
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/env.sh
FLAGS=()
if [[ "${DEVELOPER_DIR:-}" == *CommandLineTools ]]; then
  D=$DEVELOPER_DIR/Library/Developer
  FLAGS=(-Xswiftc -F"$D/Frameworks" -Xswiftc -plugin-path -Xswiftc "$DEVELOPER_DIR/usr/lib/swift/host/plugins/testing"
         -Xlinker -F"$D/Frameworks" -Xlinker -rpath -Xlinker "$D/Frameworks" -Xlinker -rpath -Xlinker "$D/usr/lib")
fi
# Its own build folder, so tests and app builds can run at the same time.
ARGS=(--scratch-path .build/tests -c release -Xswiftc -enable-testing ${FLAGS[@]+"${FLAGS[@]}"})
swift build --build-tests "${ARGS[@]}"
# The suite takes seconds; a hang should fail, not wait forever.
exec perl -e 'alarm 60; exec @ARGV' swift test --skip-build "${ARGS[@]}" "$@"

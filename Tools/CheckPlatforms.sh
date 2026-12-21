#!/bin/bash
set -euo pipefail
info="$1/Contents/Info.plist"
binary="$1/Contents/MacOS/$(plutil -extract CFBundleExecutable raw "$info")"
for arch in arm64 x86_64; do
    xcrun lipo "$binary" -verify_arch "$arch"
    declared="$(plutil -extract LSMinimumSystemVersionByArchitecture."$arch" raw "$info" 2>/dev/null || true)"
    if [[ "$arch" = arm64 ]]; then declared="$(plutil -extract LSMinimumSystemVersion raw "$info")"; fi
    actual="$(xcrun vtool -arch "$arch" -show-build "$binary" | awk '$1=="minos"{print $2}')"
    echo "$arch minos $actual, plist $declared"
    [[ -n "$actual" && "$actual" == "$declared" ]]
done

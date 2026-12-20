#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
staging="$(mktemp -d "$PWD/build/check-update.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT
for mode in automatic manual; do
    base="$staging/$mode"
    build/update-fixture "$base" build/update-old build/update-new
    installed="$base/Applications/Clips.app"
    open -n -g "$installed"
    for ((attempt=0; attempt<450; attempt++)); do
        if [[ -f "$base/result" ]]; then break; fi
        sleep 0.1
    done
    test -f "$base/result" || { echo "Timed out waiting for $mode update"; exit 1; }
    cat "$base/result"
    [[ "$(<"$base/result")" == PASS* ]]
    codesign --verify --strict --all-architectures "$installed"
    cmp "$installed/Contents/MacOS/Clips" "$base/release/Clips.app/Contents/MacOS/Clips"
    test "$(plutil -extract CFBundleShortVersionString raw "$installed/Contents/Info.plist")" = 1.0.2
    if [[ "$mode" == manual ]]; then
        mkdir -p build/preview
        cp "$base/updated.png" build/preview/after-update.png
    fi
done

#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
# Keep test databases outside user folders that require a Documents permission prompt.
staging="$(mktemp -d "${TMPDIR:-/tmp}/Clips-test-update.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT
for mode in legacy automatic manual delayed later crash database late hang; do
    base="$staging/$mode"
    old=build/update-old
    if [[ "$mode" == legacy ]]; then old=build/update-legacy; fi
    build/update-fixture "$base" "$old" build/update-new
    installed="$base/Applications/Clips.app"
    cp "$installed/Contents/MacOS/Clips" "$base/old-signed"
    open -n -g "$installed"
    for ((attempt=0; attempt<450; attempt++)); do
        if [[ -f "$base/result" ]]; then break; fi
        sleep 0.1
    done
    test -f "$base/result" || { echo "Timed out waiting for $mode update"; exit 1; }
    cat "$base/result"
    [[ "$(<"$base/result")" == PASS* ]]
    codesign --verify --strict --all-architectures "$installed"
    case "$mode" in
        later|crash|database|late|hang)
            test "$(plutil -extract CFBundleShortVersionString raw "$installed/Contents/Info.plist")" = 1.0.2
            cmp "$installed/Contents/MacOS/Clips" "$base/old-signed"
            ;;
        *)
            cmp "$installed/Contents/MacOS/Clips" "$base/release/Clips.app/Contents/MacOS/Clips"
            test "$(plutil -extract CFBundleShortVersionString raw "$installed/Contents/Info.plist")" = 1.0.3
            ;;
    esac
    if [[ "$mode" == manual ]]; then
        mkdir -p build/preview
        cp "$base/updated.png" build/preview/after-update.png
    fi
done

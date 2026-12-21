#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
# Keep test databases outside user folders that require a Documents permission prompt.
staging="$(mktemp -d "${TMPDIR:-/tmp}/Clips-test-update.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT
for mode in legacy automatic manual delayed later crash database late hang from110 rollback110 auto111 manual111 rollback111 auto112 manual112 rollback112; do
    base="$staging/$mode"
    old=build/update-old
    prior=1.0.2
    next=1.0.3
    if [[ "$mode" == *110 ]]; then
        old=build/update-110
        prior=1.1.0
        next=1.1.1
    elif [[ "$mode" == *111 ]]; then
        old=build/update-111
        prior=1.1.1
        next=1.1.2
    elif [[ "$mode" == *112 ]]; then
        old=build/update-112
        prior=1.1.2
        next=1.1.3
    fi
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
        later|crash|database|late|hang|rollback110|rollback111|rollback112)
            test "$(plutil -extract CFBundleShortVersionString raw "$installed/Contents/Info.plist")" = "$prior"
            cmp "$installed/Contents/MacOS/Clips" "$base/old-signed"
            ;;
        *)
            cmp "$installed/Contents/MacOS/Clips" "$base/release/Clips.app/Contents/MacOS/Clips"
            test "$(plutil -extract CFBundleShortVersionString raw "$installed/Contents/Info.plist")" = "$next"
            ;;
    esac
    if [[ "$mode" == manual || "$mode" == manual111 || "$mode" == manual112 ]]; then
        mkdir -p build/preview
        cp "$base/updated.png" "build/preview/after-update${mode#manual}.png"
    fi
done

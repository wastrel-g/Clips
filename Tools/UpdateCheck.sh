#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
# Keep test databases outside user folders that require a Documents permission prompt.
staging="$(mktemp -d "${TMPDIR:-/tmp}/Clips-test-update.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT
for mode in legacy automatic manual delayed later crash database late hang from110 rollback110 auto111 manual111 rollback111 auto112 manual112 rollback112 auto113 manual113 rollback113 auto114 manual114 rollback114; do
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
    elif [[ "$mode" == *113 ]]; then
        old=build/update-113
        prior=1.1.3
        next=1.1.4
    elif [[ "$mode" == *114 ]]; then
        old=build/update-114
        prior=1.1.4
        next=1.1.5
    fi
    if [[ "$mode" == legacy ]]; then old=build/update-legacy; fi
    build/update-fixture "$base" "$old" build/update-new
    installed="$base/Applications/Clips.app"
    cp "$installed/Contents/MacOS/Clips" "$base/old-signed"
    echo "Checking $mode ($prior to $next)"
    build/update-fixture "$base" --run
    test -f "$base/result" || { echo "Timed out waiting for $mode update"; exit 1; }
    cat "$base/result"
    [[ "$(<"$base/result")" == PASS* ]]
    codesign --verify --strict --all-architectures "$installed"
    case "$mode" in
        later|crash|database|late|hang|rollback110|rollback111|rollback112|rollback113|rollback114)
            test "$(plutil -extract CFBundleShortVersionString raw "$installed/Contents/Info.plist")" = "$prior"
            cmp "$installed/Contents/MacOS/Clips" "$base/old-signed"
            ;;
        *)
            cmp "$installed/Contents/MacOS/Clips" "$base/release/Clips.app/Contents/MacOS/Clips"
            test "$(plutil -extract CFBundleShortVersionString raw "$installed/Contents/Info.plist")" = "$next"
            ;;
    esac
    if [[ "$mode" == manual || "$mode" == manual111 || "$mode" == manual112 || "$mode" == manual113 || "$mode" == manual114 ]]; then
        mkdir -p build/preview
        cp "$base/updated.png" "build/preview/after-update${mode#manual}.png"
    fi
done

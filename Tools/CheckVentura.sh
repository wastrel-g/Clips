#!/bin/bash
# Probe both binaries outside the release build. Set DEVELOPER_DIR for a different local Xcode.
set -euo pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d "${TMPDIR:-/tmp}/Clips-Ventura.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
for arch in arm64 x86_64; do
    xcrun swiftc -print-target-info -target "$arch-apple-macosx13.0" > "$stage/$arch.json"
    cat "$stage/$arch.json"
done
resources="$(plutil -extract paths.runtimeResourcePath raw "$stage/x86_64.json")"
if [[ -f "$resources/macosx/libswiftCompatibilityPacks.a" ]]; then
    xcrun lipo -info "$resources/macosx/libswiftCompatibilityPacks.a"
fi
flags=(-swift-version 5 -parse-as-library -warnings-as-errors -Osize -whole-module-optimization -target x86_64-apple-macosx13.0)
status=0
for product in Clips Installer; do
    files=(Sources/*.swift)
    if [[ "$product" == Installer ]]; then
        files=(Sources/Localization.swift Tools/Installer.swift Tools/InstallerWindow.swift Tools/InstallPayload.swift)
    fi
    echo "$product x86_64 13.0"
    xcrun swiftc "${flags[@]}" -c "${files[@]}" -o "$stage/$product.o"
    xcrun vtool -show-build "$stage/$product.o"
    if xcrun swiftc -target x86_64-apple-macosx13.0 -Xlinker -fatal_warnings "$stage/$product.o" -o "$stage/$product"; then
        xcrun vtool -show-build "$stage/$product"
    else
        status=1
    fi
done
exit "$status"

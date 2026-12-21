#!/bin/bash
# Keep the Intel Ventura trial completely separate from distribution artifacts.
set -euo pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d "${TMPDIR:-/tmp}/Clips-Ventura.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT

for arch in arm64 x86_64; do
    xcrun swiftc -print-target-info -target "$arch-apple-macosx13.0" > "$stage/$arch.json"
    cat "$stage/$arch.json"
done
resources="$(plutil -extract paths.runtimeResourcePath raw "$stage/x86_64.json")"
lib=libswiftCompatibilityPacks.a
compiler='xcrun swiftc'
unset CLIPS_VENTURA_RESOURCES
if ! xcrun lipo "$resources/macosx/$lib" -verify_arch x86_64 2>/dev/null; then
    # Some newer Command Line Tools only ship Apple silicon back-deployment
    # support. Take exactly one archive from a pinned, signed Swift.org package.
    pkg="${SWIFT_VENTURA_PKG:-}"
    if [[ ! -f "$pkg" ]]; then
        echo 'Select a compatible Xcode or set SWIFT_VENTURA_PKG to the official Swift 6.3.2 macOS package. See docs/releases.md.' >&2
        exit 1
    fi
    test "$(shasum -a 256 "$pkg" | cut -d' ' -f1)" = 3dd8da736318b6f0a5d7c01b039dd8511f7994cababf9b10534dce1b19ccdca7
    LC_ALL=C pkgutil --check-signature "$pkg" | tee "$stage/signature"
    grep -Fq 'Developer ID Installer: Swift Open Source (V9AUD2URP3)' "$stage/signature"
    pkgutil --expand-full "$pkg" "$stage/package"
    packs="$stage/package/swift-6.3.2-RELEASE-osx-package.pkg/Payload/usr/lib/swift/macosx/$lib"
    test "$(shasum -a 256 "$packs" | cut -d' ' -f1)" = b88eff22a5a60c9a82e173316d0606d0433202d87904357d39438b4266472a20
    xcrun lipo "$packs" -verify_arch x86_64
    xcrun lipo "$packs" -verify_arch arm64
    # swiftc uses an absolute resource path for this archive, not a -L lookup.
    # Retain this compiler's SDK and all its other modules in a temporary tree.
    export CLIPS_VENTURA_RESOURCES="$stage/resources"
    mkdir -p "$CLIPS_VENTURA_RESOURCES/macosx"
    for part in "$resources"/*; do
        if [[ "${part##*/}" != macosx ]]; then ln -s "$part" "$CLIPS_VENTURA_RESOURCES/"; fi
    done
    for part in "$resources"/macosx/*; do
        if [[ "${part##*/}" != "$lib" ]]; then ln -s "$part" "$CLIPS_VENTURA_RESOURCES/macosx/"; fi
    done
    ln -s "$packs" "$CLIPS_VENTURA_RESOURCES/macosx/$lib"
    compiler='xcrun swiftc -resource-dir "$$CLIPS_VENTURA_RESOURCES"'
fi

# Use the shipping recipes, including fatal linker warnings, signing, archive
# round trips and Mach-O/Info.plist checks on both universal products.
trial="$stage/project"
mkdir "$trial"
cp -R Makefile Sources Resources Tools "$trial/"
plutil -replace LSMinimumSystemVersionByArchitecture.x86_64 -string 13.0 "$trial/Resources/Info.plist"
make -C "$trial" SWIFT="$compiler" SIGN_IDENTITY=- MIN_x86_64=13.0 verify installer
for app in "Clips" "Clips Installer"; do
    Tools/CheckPlatforms.sh "$trial/build/$app.app"
done
if [[ "${1:-}" == candidate ]]; then
    mkdir -p build
    out="$(mktemp -d "$PWD/build/ventura-XXXXXXXX")"
    cp "$trial/build/Clips.zip" "$trial/build/Clips-Installer.zip" "$out/"
    echo "Local Intel 13 test only. Run the hardware checks in docs/releases.md before changing the supported minimum."
    echo "Candidate $out"
fi

#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
staging="$(mktemp -d "$PWD/build/pack.XXXXXXXX")"
mounted=0
volume="$staging/volume"
python="$PWD/build/installer-python/bin/python"
unmount() {
    diskutil eject "$volume" >/dev/null || return 1
    mounted=0
}
cleanup() {
    if [[ "$mounted" == 1 ]]; then
        unmount || return
    fi
    rm -rf "$staging"
}
trap cleanup EXIT

mkdir "$volume"
ditto -x -k build/Clips.zip "$staging/archive"
sourceApp="$staging/archive/Clips.app"
codesign --verify --strict --all-architectures --verbose=2 "$sourceApp"
test "$(plutil -extract CFBundleIdentifier raw "$sourceApp/Contents/Info.plist")" = dev.wstrl.Clips
verify_copy() {
    codesign --verify --strict --all-architectures --verbose=2 "$1"
    cmp "$sourceApp/Contents/MacOS/Clips" "$1/Contents/MacOS/Clips"
    cmp "$sourceApp/Contents/Info.plist" "$1/Contents/Info.plist"
    cmp "$sourceApp/Contents/Resources/Clips.icns" "$1/Contents/Resources/Clips.icns"
}
if [[ -d build/Clips.app ]]; then verify_copy build/Clips.app; fi

xcrun swiftc -D ARTWORK -swift-version 5 -parse-as-library -warnings-as-errors \
    Tools/Installer.swift -o "$staging/artwork"
"$staging/artwork" "$staging"
(cd "$staging" && tiffutil -cathidpicheck Wave.tiff Wave@2x.tiff -out Background.tiff)

verify_dmg() {
    hdiutil verify -quiet "$1"
    hdiutil attach -nobrowse -readonly -noautoopen -mountpoint "$volume" -quiet "$1"
    mounted=1
    verify_copy "$volume/Clips.app"
    "$python" Tools/InstallerLayout.py --verify "$volume" "$staging/layout.json"
    cmp "$staging/Background.tiff" "$volume/.background/Wave.tiff"
    unmount
}

case "$1" in
    dmg)
        hdiutil create -quiet -size 24m -volname Clips -fs HFS+ "$staging/edit.dmg"
        hdiutil attach -readwrite -nobrowse -noautoopen -mountpoint "$volume" -quiet "$staging/edit.dmg"
        mounted=1
        ditto "$sourceApp" "$volume/Clips.app"
        ln -s /Applications "$volume/Applications"
        mkdir "$volume/.background"
        cp "$staging/Background.tiff" "$volume/.background/Wave.tiff"
        "$python" Tools/InstallerLayout.py "$volume" "$staging/layout.json"
        unmount
        hdiutil convert "$staging/edit.dmg" -format UDZO -o "$staging/Clips.dmg" -quiet
        verify_dmg "$staging/Clips.dmg"
        mv "$staging/Clips.dmg" build/Clips.dmg
        ;;
    verify)
        verify_dmg build/Clips.dmg
        ditto -x -k build/Clips-Installer.zip "$staging/installer"
        app="$staging/installer/Установка Clips.app"
        codesign --verify --strict --all-architectures --verbose=2 "$app"
        cmp build/Clips.zip "$app/Contents/Resources/Clips.zip"
        (cd build && shasum -a 256 Clips.zip Clips.dmg Clips-Installer.zip > SHA256SUMS)
        ;;
    *) exit 2 ;;
esac

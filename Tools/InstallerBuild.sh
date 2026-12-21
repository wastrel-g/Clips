#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
staging="$(mktemp -d "$PWD/build/installer.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT
mode="$1"
sourceFiles=(Sources/Localization.swift Tools/Installer.swift Tools/InstallerWindow.swift Tools/InstallPayload.swift)
name="Clips Installer"
id=dev.wstrl.Clips.installer
flags=(-parse-as-library -swift-version 5 -warnings-as-errors)
if [[ "$mode" != release ]]; then
    id="$id.check"
    name="ClipsInstallerCheck"
    sourceFiles+=(Tools/InstallerChecks.swift)
    flags+=(-D INSTALLER_TEST)
fi
bundle="$staging/$name.app"
content="$bundle/Contents"
mkdir -p "$content/MacOS" "$content/Resources"
ditto -x -k build/Clips.zip "$staging/source"
original="$staging/source/Clips.app"
codesign --verify --strict --all-architectures "$original"
info="$content/Info.plist"
cp "$original/Contents/Info.plist" "$info"
test "$(plutil -extract CFBundleIdentifier raw "$info")" = dev.wstrl.Clips
cp "$original/Contents/Resources/Clips.icns" "$content/Resources/"
cp build/Clips.zip "$content/Resources/"
plutil -replace CFBundleIdentifier -string "$id" "$info"
plutil -replace CFBundleName -string "$name" "$info"
plutil -replace CFBundleDisplayName -string "$name" "$info"
plutil -replace CFBundleExecutable -string ClipsInstaller "$info"
plutil -remove LSUIElement "$info"
plutil -remove NSPasteboardUsageDescription "$info"
plutil -remove ClipsUpdatePublicKey "$info"
for language in en ru de it ja uk pt-BR zh-Hans; do
    mkdir -p "$content/Resources/$language.lproj"
    plutil -lint -- "Resources/$language.lproj/Installer.strings"
    cp "Resources/$language.lproj/Localizable.strings" "$content/Resources/$language.lproj/"
    cp "Resources/$language.lproj/Installer.strings" "$content/Resources/$language.lproj/InfoPlist.strings"
done
plutil -insert ClipsArchiveSHA256 -string "$(shasum -a 256 build/Clips.zip | cut -d' ' -f1)" "$info"
plutil -lint -- "$info"
compile() {
    xcrun swiftc "$@" -Xlinker -fatal_warnings -Osize -whole-module-optimization "${flags[@]}" "${sourceFiles[@]}"
}
if [[ "$mode" == release ]]; then
    armMin="$(plutil -extract LSMinimumSystemVersion raw "$info")"
    intelMin="$(plutil -extract LSMinimumSystemVersionByArchitecture.x86_64 raw "$info")"
    compile -target "arm64-apple-macosx$armMin" -o "$staging/arm"
    compile -target "x86_64-apple-macosx$intelMin" -o "$staging/intel"
    xcrun lipo -create "$staging/arm" "$staging/intel" -output "$content/MacOS/ClipsInstaller"
else
    compile -o "$content/MacOS/ClipsInstaller"
fi
timestamp=--timestamp=none
if [[ "${SIGN_IDENTITY:--}" != - ]]; then timestamp=--timestamp; fi
codesign --options runtime --force "$timestamp" --sign "${SIGN_IDENTITY:--}" "$bundle"
codesign --verify --strict --all-architectures --verbose=2 "$bundle"
case "$mode" in
    release)
        Tools/CheckPlatforms.sh "$bundle"
        ditto -c -k --sequesterRsrc --keepParent "$bundle" "$staging/Clips-Installer.zip"
        ditto -x -k "$staging/Clips-Installer.zip" "$staging/verify"
        codesign --verify --strict --all-architectures "$staging/verify/$name.app"
        cmp build/Clips.zip "$staging/verify/$name.app/Contents/Resources/Clips.zip"
        mv "$staging/Clips-Installer.zip" build/Clips-Installer.zip
        ditto "$bundle" "build/$name.app"
        codesign --verify --strict --all-architectures "build/$name.app"
        ;;
    check)
        for locale in en ru de it ja uk pt-BR zh-Hans; do
            for action in return drag personal; do
                "$content/MacOS/ClipsInstaller" --check "$PWD/build/preview" "$locale" "$action" -AppleLanguages "($locale)"
            done
        done
        ;;
    inspect)
        ditto "$bundle" "build/$name.app"
        open -n "build/$name.app"
        ;;
    *) exit 2 ;;
esac

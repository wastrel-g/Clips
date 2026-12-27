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
    id="$id.check.$(uuidgen)"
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
for language in en ru de it ja uk pt-BR zh-Hans fa; do
    mkdir -p "$content/Resources/$language.lproj"
    plutil -lint -- "Resources/$language.lproj/Installer.strings"
    # The full catalogs are already in Clips.zip. Include only installer keys and
    # the shared language/plural strings. Fail the build on dynamic or missing keys.
    catalog="$content/Resources/$language.lproj/Localizable.strings"
    LC_ALL=C awk '
        FILENAME ~ /\.swift$/ {
            while (match($0, /(^|[^[:alnum:]_])tr[[:space:]]*\(/)) {
                $0 = substr($0, RSTART + RLENGTH)
                if (!match($0, /^"[-a-zA-Z0-9._]+"[),]/)) {
                    print FILENAME ":" FNR ": expected a literal installer key" > "/dev/stderr"
                    exit 1
                }
                required[substr($0, 1, RLENGTH - 1)] = 1
            }
            next
        }
        $1 in required || /^"(language\.system|bytes\.(one|few|many|other))"/ {
            print
            delete required[$1]
        }
        END {
            for (key in required) {
                print FILENAME ": missing " key > "/dev/stderr"
                exit 1
            }
        }
    ' "${sourceFiles[@]:1}" "Resources/$language.lproj/Localizable.strings" > "$catalog"
    plutil -lint -- "$catalog"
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
    if [[ "$intelMin" == 13.0 && -n "${CLIPS_VENTURA_RESOURCES:-}" ]]; then
        flags+=(-resource-dir "$CLIPS_VENTURA_RESOURCES")
    fi
    compile -target "x86_64-apple-macosx$intelMin" -o "$staging/intel"
    xcrun lipo -create "$staging/arm" "$staging/intel" -output "$content/MacOS/ClipsInstaller"
else
    compile -o "$content/MacOS/ClipsInstaller"
fi
xcrun strip -S -x "$content/MacOS/ClipsInstaller"
timestamp=--timestamp=none
identity="${SIGN_IDENTITY:--}"
if [[ "$mode" != release ]]; then identity=-; fi
if [[ "$identity" != - && "$identity" != "${RELEASE_IDENTITY:-}" ]]; then timestamp=--timestamp; fi
codesign --options runtime --force "$timestamp" --sign "$identity" "$bundle"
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
        for locale in en ru de it ja uk pt-BR zh-Hans fa; do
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

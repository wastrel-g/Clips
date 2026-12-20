#!/bin/bash
# Called only by the explicit notarized-update-feed target on a release Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${SIGN_IDENTITY:-}" != "Developer ID Application: "* || -z "${NOTARY_PROFILE:-}" ]]; then
    echo "Set SIGN_IDENTITY to a Developer ID Application identity and NOTARY_PROFILE to a saved Keychain profile." >&2
    exit 1
fi
security find-identity -v -p codesigning | grep -Fq "\"$SIGN_IDENTITY\"" || {
    echo "Developer ID identity unavailable." >&2
    exit 1
}
xcrun --find notarytool >/dev/null
xcrun --find stapler >/dev/null
if [[ "$1" == check ]]; then exit 0; fi
[[ "$1" == submit ]] || exit 2
staging="$(mktemp -d "$PWD/build/notary.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT

submit() {
    local package=$1 target=$2
    codesign --verify --strict --verbose=2 "$target"
    codesign --display --verbose=4 "$target" 2>&1 | grep -Fqx "Authority=$SIGN_IDENTITY"
    xcrun notarytool submit "$package" --keychain-profile "$NOTARY_PROFILE" --wait \
        --output-format json > "$staging/result.json"
    [[ "$(plutil -extract status raw "$staging/result.json")" == Accepted ]] || {
        echo "Apple did not accept the submission. Check the notarytool log." >&2
        exit 1
    }
    xcrun stapler staple "$target"
    xcrun stapler validate "$target"
}

submit build/Clips.zip build/Clips.app
# Rebuild the containers around the stapled application before submitting them.
make package
submit build/Clips-Installer.zip "build/Clips Installer.app"
ditto -c -k --sequesterRsrc --keepParent "build/Clips Installer.app" "$staging/Clips-Installer.zip"
mv "$staging/Clips-Installer.zip" build/Clips-Installer.zip
codesign --force --timestamp --sign "$SIGN_IDENTITY" build/Clips.dmg
submit build/Clips.dmg build/Clips.dmg
Tools/Package.sh verify
spctl --assess --type execute --verbose build/Clips.app
spctl --assess --type execute --verbose "build/Clips Installer.app"
spctl --assess --type open --context context:primary-signature --verbose build/Clips.dmg

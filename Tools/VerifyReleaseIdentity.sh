#!/bin/bash
# Public certificates only. Inspect the archives that will be distributed.
set -euo pipefail

cd "$(dirname "$0")/.."
identity="$1"
[[ "$identity" =~ ^[0-9A-Fa-f]{40}$ ]] || { echo "Expected a code signing certificate fingerprint." >&2; exit 1; }
scratch="$(mktemp -d "$PWD/build/check-identity.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
ditto -x -k build/Clips.zip "$scratch"
ditto -x -k build/Clips-Installer.zip "$scratch"
cmp build/Clips.zip "$scratch/Clips Installer.app/Contents/Resources/Clips.zip"

verify() {
    # Checking only the embedded signature would also accept a new ad hoc identity.
    local requirement="identifier \"$2\" and certificate leaf = H\"$identity\""
    codesign --verify --strict --all-architectures -R="$requirement" "$scratch/$1"
}
verify Clips.app dev.wstrl.Clips
verify "Clips Installer.app" dev.wstrl.Clips.installer
echo "Verified release signing identity and embedded archive"

#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/../build"
files=(Clips.zip Clips.dmg Clips-Installer.zip Clips-update.json)
list="$(mktemp ./SHA256SUMS.XXXXXXXX)"
trap 'rm -f "$list"' EXIT
shasum -a 256 "${files[@]}" > "$list"
case "$1" in
    write)
        chmod 644 "$list"
        mv "$list" SHA256SUMS
        exec ../Tools/Checksums.sh verify
        ;;
    verify) ;;
    *) exit 2 ;;
esac
# A partial manifest can pass shasum -c. Check the exact names, count and contents first.
cmp "$list" SHA256SUMS 2>/dev/null || {
    echo 'Release files have changed or SHA256SUMS is incomplete.' >&2
    exit 1
}
shasum -a 256 -c SHA256SUMS

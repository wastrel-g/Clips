#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
staging="$(mktemp -d "$PWD/build/check-sums.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT
mkdir "$staging/Tools" "$staging/build"
cp Tools/Checksums.sh "$staging/Tools"
cd "$staging"
files=(Clips.zip Clips.dmg Clips-Installer.zip Clips-update.json)
for file in "${files[@]}"; do printf '%s\n' "$file" > "build/$file"; done
Tools/Checksums.sh write >/dev/null
test "$(wc -l < build/SHA256SUMS)" -eq 4
for file in "${files[@]}"; do
    echo "new data" >> "build/$file"
    if Tools/Checksums.sh verify >/dev/null 2>&1; then exit 1; fi
    printf '%s\n' "$file" > "build/$file"
done
Tools/Checksums.sh verify >/dev/null
sed -i '' '4d' build/SHA256SUMS
if Tools/Checksums.sh verify >/dev/null 2>&1; then exit 1; fi
echo 'PASS four release files, repack detection and incomplete manifest'

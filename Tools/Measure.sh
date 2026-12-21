#!/bin/sh
set -eu
case "${1-}" in quick|long) ;; *) exit 2 ;; esac
dest=build/measure
mkdir -p "$dest"
work=$(mktemp -d "$dest/.run.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
{
    sysctl -n hw.model
    sw_vers -productVersion
    sw_vers -buildVersion
    uname -m
    xcrun --sdk macosx --show-sdk-version
    xcrun swiftc -version
} > "$work/$1-system.txt"
run() {
    echo "Measuring $1"
    build/measure-bin "--$1" > "$work/$1.tsv"
    cut -f 1-5 "$work/$1.tsv"
}
# Load the entire run before starting a long sample, even if the script
# is edited while the measurements are in progress.
measure() {
    case "$1" in
        quick)
            build/release-tests --measure "$work/search.tsv"
            run boot
            run actions
            run writes
            run images
            ;;
        long)
            run capture
            run paced
            run soak
            ;;
    esac

    # Compare only successful runs on the same host class, OS, SDK and compiler.
    # A median beyond both the old p95 and +15% is a reason to repeat the run.
    # Correctness and operation counts are enforced in the executable itself.
    if [ "$1" = quick ]; then
        table="$work/trends.tsv"
        printf 'scenario\tprevious_ms\tcurrent_ms\tchange_percent\trecheck\n' > "$table"
        if cmp -s "$work/quick-system.txt" "$dest/quick-system.txt"; then
            for mode in search boot actions writes images; do
                [ -s "$dest/$mode.tsv" ] || continue
                LC_ALL=C awk -F '\t' '
                    $2 == "ms" && $3 >= 20 {
                        if (FNR == NR) { median[$1]=$4; p95[$1]=$5; next }
                        if (median[$1] > 0) {
                            change=100*($4/median[$1]-1)
                            retry=($4 > p95[$1] && change > 15)
                            printf "%s\t%s\t%s\t%.2f\t%s\n", $1, median[$1], $4, change, (retry ? "yes":"no")
                        }
                    }' "$dest/$mode.tsv" "$work/$mode.tsv" >> "$table"
            done
            cat "$table"
        fi
    fi
    mv "$work"/* "$dest/"
}

measure "$@"

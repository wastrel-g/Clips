#!/bin/sh
set -eu
case "${1-}" in quick|long) ;; *) exit 2 ;; esac
dest=build/measure
mkdir -p "$dest"
work=$(mktemp -d "$dest/.run.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
# Record the active source and mode, never battery charge, time remaining or device IDs.
power_profile() {
    LC_ALL=C pmset -g batt | awk -F"'" 'NR == 1 { source = $2 }
        END { print "power_source=" (source == "" ? "unknown" : source) }'
    LC_ALL=C pmset -g | awk '$1 == "lowpowermode" || $1 == "powermode" || $1 == "highpowermode" {
        print $1 "=" $2
    }' | LC_ALL=C sort
}
power_profile > "$work/.power-start"
{
    sysctl -n hw.model
    sw_vers -productVersion
    sw_vers -buildVersion
    uname -m
    xcrun --sdk macosx --show-sdk-version
    xcrun swiftc -version
    cat "$work/.power-start"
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
            run idle
            run paced
            run soak
            ;;
    esac

    # Never use a mixed power profile as the baseline for the next run.
    power_profile > "$work/.power-end"
    if ! cmp -s "$work/.power-start" "$work/.power-end" || grep -qx 'power_source=unknown' "$work/.power-start"; then
        echo 'power_profile=unavailable_or_changed' >> "$work/$1-system.txt"
        sed 's/^/end_/' "$work/.power-end" >> "$work/$1-system.txt"
    fi
    # A median beyond both the old p95 and +15% is a reason to repeat the run.
    # Correctness and operation counts are enforced in the executable itself.
    if [ "$1" = quick ]; then
        table="$work/trends.tsv"
        printf 'scenario\tprevious_ms\tcurrent_ms\tchange_percent\trecheck\n' > "$table"
        if grep -q '^power_profile=' "$work/quick-system.txt"; then
            echo "Skipping trends because the power profile changed or could not be determined."
        elif cmp -s "$work/quick-system.txt" "$dest/quick-system.txt"; then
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
        elif [ -f "$dest/quick-system.txt" ]; then
            echo "Skipping trends because the Mac, system, tools or power settings differ from the previous run."
        fi
    fi
    mv "$work"/* "$dest/"
}

measure "$@"

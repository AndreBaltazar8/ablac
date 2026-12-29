#!/usr/bin/env bash
# Exercise the reader through its real command. Each callback must force
# the outer caches to miss and compare the rebuilt output with its reference.
check_cache_member() (
    set -euo pipefail
    local member=$1 other=$2 rebuild=$3 mode offset byte size tmp
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    cp "$member" "$tmp/good"
    cp "$other" "$tmp/other"
    size=$(wc -c <"$tmp/good")
    for mode in swap empty truncated zeros stale flipped; do
        case $mode in
            swap) cp "$tmp/other" "$member" ;;
            empty) : >"$member" ;;
            truncated) head -c "$((size-1))" "$tmp/good" >"$member" ;;
            zeros) head -c "$size" /dev/zero >"$member" ;;
            stale) dd if="$tmp/other" of="$member" bs=1 count=32 seek="$((size/2-16))" conv=notrunc 2>/dev/null ;;
            flipped)
                offset=$((size/2))
                byte=$(od -An -tu1 -j "$offset" -N1 "$tmp/good")
                printf "\\$(printf '%03o' "$((byte ^ 1))")" | dd of="$member" bs=1 seek="$offset" conv=notrunc 2>/dev/null ;;
        esac
        if cmp -s "$member" "$tmp/good"; then echo "$member unchanged by $mode" >&2; exit 1; fi
        "$rebuild" >"$tmp/log" 2>&1 || { cat "$tmp/log" >&2; echo "$member failed after $mode" >&2; exit 1; }
        if [[ -s $tmp/log ]]; then cat "$tmp/log" >&2; exit 1; fi
        cmp "$member" "$tmp/good" || { echo "$member unrepaired after $mode" >&2; exit 1; }
    done
)

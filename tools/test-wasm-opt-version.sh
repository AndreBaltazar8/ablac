#!/usr/bin/env bash
# tools/check-wasm-opt-version.sh against stand-in wasm-opt programs: a version at, above and below the minimum, the older
# `version_NNN` spelling, text with no version, a missing tool, and --report on each.
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
check="$root/tools/check-wasm-opt-version.sh"
minimum=$(tr -d ' \t\r\n' < "$root/tools/wasm-opt-min-version")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { echo "wasm-opt version: $1" >&2; exit 1; }

# standin NAME OUTPUT: a wasm-opt that prints OUTPUT for --version.
standin() { printf '#!/bin/sh\necho "%s"\n' "$2" > "$work/$1"; chmod +x "$work/$1"; }
# expect STATUS TEXT ARGS...: the script's exit status, and TEXT in its output.
expect() {
    local want=$1 text=$2 got out
    shift 2
    set +e
    out=$("$check" "$@" 2>&1)
    got=$?
    set -e
    [[ $got == "$want" ]] || fail "$*: exit $got, wanted $want ($out)"
    [[ $out == *"$text"* ]] || fail "$*: no '$text' in: $out"
}

standin at "wasm-opt version $minimum (version_$minimum)"
standin above "wasm-opt version $((minimum + 1)) (version_$((minimum + 1))-3-gabcdef)"
standin below "wasm-opt version $((minimum - 1)) (version_$((minimum - 1)))"
standin old "wasm-opt version_105"
standin nothing "no version here"
expect 0 "version $minimum (minimum $minimum)" "$work/at"
expect 0 "version $((minimum + 1))" "$work/above"
expect 1 "version $((minimum - 1))" "$work/below"
expect 1 "version 105" "$work/old"
expect 2 "prints no version" "$work/nothing"
expect 2 "none found" "$work/missing"
expect 0 "version $((minimum - 1))" --report "$work/below"
expect 0 "version 105" --report "$work/old"
expect 0 "prints no version" --report "$work/nothing"
expect 0 "none found" --report "$work/missing"

echo "wasm-opt version: at, above and below the minimum, the old spelling, text without a version and a missing tool all answered as documented"

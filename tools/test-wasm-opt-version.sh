#!/usr/bin/env bash
# tools/check-wasm-opt-version.sh against stand-in wasm-opt programs: a version at, above and below the minimum, the older
# `version_NNN` spelling, text with no version, a missing tool, and --report on each.
set -euo pipefail

compiler=${1:-}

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

# The compiler asks the same of a threaded Wasm build, and only of that: wasm-opt on PATH is a stand-in that prints a chosen
# version and otherwise runs the real one.
if [[ -n $compiler ]]; then
    [[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
    real=$(command -v wasm-opt) || fail "no wasm-opt to stand in for"
    cases="$root/tests/cases/wasm-threads"
    wrap() {
        mkdir -p "$work/bin-$1"
        printf '#!/bin/sh\nif [ "$1" = --version ]; then echo "%s"; exit 0; fi\nexec %s "$@"\n' "$2" "$real" > "$work/bin-$1/wasm-opt"
        chmod +x "$work/bin-$1/wasm-opt"
    }
    wrap old "wasm-opt version $((minimum - 1)) (version_$((minimum - 1)))"
    wrap pinned "wasm-opt version $minimum (version_$minimum)"
    wrap none "no version here"
    build() { # BIN TARGET OUTPUT: the release build with that wasm-opt first on PATH
        PATH="$work/bin-$1:$PATH" "$compiler" build "$cases/shared.ab" --target "$2" --no-debug --no-cache -o "$work/$3.wasm" > "$work/$3.log" 2>&1
    }
    if build old wasm32-wasi-threads old-threads; then fail "a threaded build ran with Binaryen $((minimum - 1))"; fi
    grep -q 'E_BUILD_WASM_OPT_VERSION' "$work/old-threads.log" || fail "no E_BUILD_WASM_OPT_VERSION: $(cat "$work/old-threads.log")"
    grep -q "is version $((minimum - 1))" "$work/old-threads.log" || fail "the version found is not named: $(cat "$work/old-threads.log")"
    grep -q "Binaryen $minimum or newer" "$work/old-threads.log" || fail "the minimum is not named: $(cat "$work/old-threads.log")"
    grep -q "$work/bin-old/wasm-opt" "$work/old-threads.log" || fail "the path is not named: $(cat "$work/old-threads.log")"
    [[ ! -e $work/old-threads.wasm ]] || fail "a refused threaded build left a module"
    if build none wasm32-wasi-threads none-threads; then fail "a threaded build ran with a wasm-opt that prints no version"; fi
    grep -q 'prints no version number' "$work/none-threads.log" || fail "no version-less error: $(cat "$work/none-threads.log")"
    build pinned wasm32-wasi-threads pinned-threads || fail "a threaded build refused Binaryen $minimum: $(cat "$work/pinned-threads.log")"
    build old wasm32-wasi old-ordinary || fail "an ordinary build was held to the threaded minimum: $(cat "$work/old-ordinary.log")"
    build none wasm32-wasi none-ordinary || fail "an ordinary build asked wasm-opt for its version: $(cat "$work/none-ordinary.log")"
fi

echo "wasm-opt version: at, above and below the minimum, the old spelling, text without a version and a missing tool all answered as documented"

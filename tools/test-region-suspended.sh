#!/usr/bin/env bash
# A region is left for a while when the body of a `by lazy` value first read in it runs, or when a map from outside it grows
# (tests/cases/region-suspended). It is still open: a collection, by this thread or another, would free what only the region keeps, so
# none runs until it ends, or with ABLA_GC_REGIONS=1 (an internal switch) it reads what the region holds. Top-level and class lazy values, one inside another, a map, another thread's collections, a handler of an
# event HTTP server, a transaction given up in the body; at the memory limit the program panics instead of collecting. Plain, with
# ABLA_GC_POISON=1 (a collection overwrites what it frees) and with ABLA_GC_STRESS=1 (a collection at every safe point), native
# release and --fast, and WebAssembly where wasmtime is installed. (tools/test-checked-export.sh has the contained panic.)
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
case $(uname -s) in Linux|Darwin) ;; *) echo 'region suspended: Linux and macOS only'; exit 0 ;; esac
cases=tests/cases/region-suspended
out="$root/build/region-suspended"
rm -rf "$out"
mkdir -p "$out"
fail() { echo "region suspended: $1" >&2; exit 1; }
build() {
    local name=$1 output=$2
    shift 2
    "$compiler" build "$cases/$name.ab" -o "$out/$output" --no-cache "$@" > "$out/$output.log" 2>&1 ||
        { cat "$out/$output.log" >&2; fail "$output did not build"; }
}
runs=0
check() {
    local label=$1 variant=$2 result
    shift 2
    result=$(env "$variant" "$@" 2>&1) || fail "$label, $variant: status $?: ${result:0:600}"
    [[ $result == 'region suspended ok' ]] || fail "$label, $variant: ${result:0:600}"
    runs=$((runs + 1))
}
for mode in release fast; do
    flags=()
    [[ $mode == fast ]] && flags+=(--fast)
    for name in main property http abandoned turns; do
        build "$name" "$name-$mode" ${flags[@]+"${flags[@]}"}
        for variant in ABLA_GC_X=0 ABLA_GC_POISON=1 ABLA_GC_STRESS=1; do
            check "$name ($mode)" "$variant" "$out/$name-$mode"
            check "$name ($mode), open regions collected" "$variant" env ABLA_GC_REGIONS=1 "$out/$name-$mode"
        done
    done
    # (With open regions collected, the lazy body gets by within the limit.)
    build limit "limit-$mode" ${flags[@]+"${flags[@]}"}
    status=0
    result=$(ABLA_GC_REGIONS=0 "$out/limit-$mode" 2>&1) || status=$?
    [[ $status -eq 101 && $result == *'memory limit exceeded'* ]] || fail "limit ($mode): status $status: ${result:0:300}"
done
if command -v wasmtime > /dev/null; then
    build property property.wasm --target wasm32-wasi
    check 'property (wasm)' ABLA_GC_X=0 wasmtime "$out/property.wasm"
else
    echo 'region suspended: no wasmtime, WebAssembly skipped'
fi
echo "region suspended: $runs runs keep what a suspended region holds, and the memory limit panics"

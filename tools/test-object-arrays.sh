#!/usr/bin/env bash
# An array of class instances holds their addresses, 8 bytes each, until something else is stored in it (a null, a number in an
# array<any>), which boxes it once. tests/cases/object-arrays: mixed kinds, the library's functions and the same code at compile time
# (interpreted and native), sorting and inserting where only the array holds the instances, arrays made in a region or frozen, the bytes an element takes, and arrays of resources with elements moved out. Each runs release and --fast; plain,
# with a collection at every safe point, with freed memory poisoned and with four marking threads (large: enough
# instances for all of them); and on WebAssembly.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler=$PWD/$compiler
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
fail() { echo "object arrays: $1" >&2; [[ -z ${2:-} ]] || tail -5 "$2" >&2; exit 1; }
cases=tests/cases/object-arrays
out=$root/build/object-arrays
rm -rf "$out"
mkdir -p "$out"

build() { # NAME OUTPUT flags...
    local name=$1 output=$2
    shift 2
    "$compiler" build "$cases/$name.ab" -o "$output" --no-cache "$@" > "$output.log" 2>&1 || fail "$name does not build ($*)" "$output.log"
}
check() { # NAME LABEL command...
    local name=$1 label=$2 status=0
    shift 2
    "$@" > "$out/$name-$label.txt" 2> "$out/$name-$label.err" || status=$?
    [[ $status == 0 ]] || fail "$name ($label) exits $status" "$out/$name-$label.err"
    cmp -s "$cases/$name.txt" "$out/$name-$label.txt" || fail "$name ($label) prints something else" "$out/$name-$label.txt"
}
one() { # NAME
    local name=$1 mode setting
    build "$name" "$out/$name-release"
    build "$name" "$out/$name-fast" --fast
    for mode in release fast; do
        for setting in ABLA_GC_STRESS=0 ABLA_GC_STRESS=1 ABLA_GC_POISON=1 ABLA_GC_WORKERS=4; do
            check "$name" "$mode-$setting" env "$setting" "$out/$name-$mode"
        done
        check "$name" "$mode-marking" env ABLA_GC_WORKERS=4 ABLA_GC_STRESS=1 ABLA_GC_POISON=1 "$out/$name-$mode"
    done
    build "$name" "$out/$name.wasm" --target wasm32-wasi
    if command -v node > /dev/null; then check "$name" wasm node --no-warnings "$cases/wasi.mjs" "$out/$name.wasm"; fi
}
large() {
    local mode setting
    build large "$out/large-release"
    build large "$out/large-fast" --fast
    for mode in release fast; do
        for setting in ABLA_GC_WORKERS=0 ABLA_GC_WORKERS=4; do
            check large "$mode-$setting" env "$setting" ABLA_GC_POISON=1 "$out/large-$mode"
        done
    done
}
pids=()
large & pids+=($!)
for name in mixed library sorted inserted region resources size frozen; do one "$name" & pids+=($!); done
failed=0
for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
[[ $failed == 0 ]] || exit 1
for tier in interp jit; do
    ABLA_COMPILE_EVAL=$tier build library "$out/library-$tier" --fast
    check library "$tier" "$out/library-$tier"
done
echo 'object arrays: mixed kinds, library functions, compile time, regions and resources agree in every mode'

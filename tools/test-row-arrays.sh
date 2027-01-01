#!/usr/bin/env bash
# An array of arrays or maps holds their addresses, 8 bytes each, until something else is stored in it (a null, a number in an
# array<any>, an array that says which floats it holds), which boxes it once. tests/cases/row-arrays: mixed kinds, arrays that hold
# themselves, erased float arrays, the library's functions and the same code at compile time (interpreted and native), arrays grown and
# boxed in a region or frozen, the bytes an element takes, resources, and rows replaced while another thread collects. Each runs release
# and --fast; plain, with a collection at every safe point, with freed memory poisoned and with four marking threads (large: arrays that
# the threads scan in pieces); and on WebAssembly. The expected texts are those of boxed rows, except size's.
# ROW_ARRAYS_CASES picks cases.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler=$PWD/$compiler
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
fail() { echo "row arrays: $1" >&2; [[ -z ${2:-} ]] || tail -5 "$2" >&2; exit 1; }
cases=tests/cases/row-arrays
out=${ROW_ARRAYS_OUT:-$root/build/row-arrays}
rm -rf "$out"
mkdir -p "$out"

build() { # NAME OUTPUT flags...
    local name=$1 output=$2 source=$cases/$1.ab library=${ABLA_STDLIB:-$root/stdlib}
    shift 2
    # floats reads a value's header, which only the runtime's own modules may.
    if [[ $name == floats ]]; then source=$out/fixture/floats.ab library=$out/fixture/stdlib; fi
    ABLA_STDLIB=$library "$compiler" build "$source" -o "$output" --no-cache "$@" > "$output.log" 2>&1 ||
        fail "$name does not build ($*)" "$output.log"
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
    [[ $name != floats ]] || tools/runtime-fixture.sh "$root/$cases/floats.ab" "$out/fixture" > /dev/null
    build "$name" "$out/$name-release"
    build "$name" "$out/$name-fast" --fast
    for mode in release fast; do
        for setting in ABLA_GC_STRESS=0 ABLA_GC_STRESS=1 ABLA_GC_POISON=1 ABLA_GC_WORKERS=4 ABLA_MEMORY_RESET_POISON=1; do
            check "$name" "$mode-$setting" env "$setting" "$out/$name-$mode"
        done
        check "$name" "$mode-marking" env ABLA_GC_WORKERS=4 ABLA_GC_STRESS=1 ABLA_GC_POISON=1 "$out/$name-$mode"
    done
    if [[ $name == frozen ]]; then
        for mode in release fast; do check frozen "$mode-copied" "$out/frozen-$mode" copied; done
    fi
    wasm "$name"
}
wasm() { # NAME
    build "$1" "$out/$1.wasm" --target wasm32-wasi
    if command -v node > /dev/null; then check "$1" wasm node --no-warnings tests/cases/object-arrays/wasi.mjs "$out/$1.wasm"; fi
}
native() { # NAME: threads, or too much for a collection at every safe point
    local name=$1 mode setting
    build "$name" "$out/$name-release"
    build "$name" "$out/$name-fast" --fast
    for mode in release fast; do
        for setting in ABLA_GC_WORKERS=0 ABLA_GC_WORKERS=4; do
            check "$name" "$mode-$setting" env "$setting" ABLA_GC_POISON=1 "$out/$name-$mode"
        done
    done
}
tiers() {
    local tier
    for tier in interp jit; do
        ABLA_COMPILE_EVAL=$tier build library "$out/library-$tier" --fast
        check library "$tier" "$out/library-$tier"
    done
}
pids=()
for name in ${ROW_ARRAYS_CASES:-large replaced tiers mixed cycles floats library region frozen size resources}; do
    case $name in
    large) { native large && wasm large; } & ;;
    replaced) native replaced & ;;
    tiers) tiers & ;;
    *) one "$name" & ;;
    esac
    pids+=($!)
done
failed=0
for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
[[ $failed == 0 ]] || exit 1
echo 'row arrays: mixed kinds, cycles, floats, library functions, compile time, regions, frozen groups and threads agree in every mode'

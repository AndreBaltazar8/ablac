#!/usr/bin/env bash
# Compile-time interpreter and JIT, each paired with a native build.
set -euo pipefail
unset ABLA_TEST_FAST_BUILDS
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
cd "$(dirname "${BASH_SOURCE[0]}")/.."
cases=tests/cases/array-reserve
out=build/array-reserve
mkdir -p "$out"
fail() { echo "array.reserve: $*" >&2; exit 1; }

refused() {
    if "$compiler" check "$cases/$1.ab" >"$out/$1.log" 2>&1; then fail "accepted $1"; fi
    grep -Fq "$2" "$out/$1.log" || fail "missing $2 in $1"
}
refused extension 'Choose another name for this extension'
refused borrowed 'ownership.borrow-mutation:reserve'
refused wrong 'reserve.size'
grep -Fq 'reserve.arity' "$out/wrong.log" || fail "accepted missing capacity"

# Only incrementally() has an integer array with direct element accesses.
"$compiler" --emit-llvm "$cases/stress.ab" >"$out/stress.ll"
grep -Fq "dense.array.data.field" "$out/stress.ll" || fail "reserve lost dense integer access"

for mode in interp jit; do
    export ABLA_COMPILE_EVAL=$mode
    flag=
    if [[ $mode == interp ]]; then flag=--fast; fi
    "$compiler" build $flag --no-cache "$cases/main.ab" -o "$out/main"
    ABLA_GC_STRESS=1 "$out/main" || fail "contents ($mode)"
    "$compiler" build $flag "$cases/stress.ab" -o "$out/stress"
    ABLA_MEMORY_RESET_POISON=1 ABLA_GC_STRESS=1 "$out/stress" || fail "allocation or collection ($mode)"
    "$compiler" build $flag "$cases/kinds.ab" -o "$out/kinds"
    "$out/kinds" || fail "reserved room is stored differently from appended elements ($mode)"
    "$compiler" build $flag "$cases/copies.ab" -o "$out/copies"
    ABLA_GC_POISON=1 "$out/copies" || fail "known-size copies ($mode)"
    for bad in negative huge; do
        n=-1
        if [[ $bad == huge ]]; then n=72057594037927936; fi
        message="array capacity out of range ($n)"
        "$compiler" build $flag "$cases/$bad.ab" -o "$out/$bad"
        status=0
        "$out/$bad" >"$out/$bad.log" 2>&1 || status=$?
        [[ $status == 101 ]] && grep -Fqx "panic: $message" "$out/$bad.log" || fail "$bad ($mode)"
        sed 's/fun main: int/fun bad(): int/' "$cases/$bad.ab" >"$out/ct.ab"
        printf '\nval checked = #bad()\nfun main: int = checked\n' >>"$out/ct.ab"
        if "$compiler" build --no-cache $flag "$out/ct.ab" -o "$out/ct" >"$out/ct.log" 2>&1; then
            fail "accepted $bad at compile time ($mode)"
        fi
        grep -Fq "$message" "$out/ct.log" || fail "missing $bad message ($mode)"
    done
done
# As with append, Frozen.get() returns the ordinary type. The write to the
# protected array header must fault (see test-frozen.sh).
if [[ $(uname -s) == Linux ]]; then
    "$compiler" build --fast "$cases/frozen.ab" -o "$out/frozen"
    status=0
    tools/run-limited.sh "$out/frozen" >"$out/frozen.log" 2>&1 || status=$?
    [[ $status -ne 0 ]] && grep -qx before "$out/frozen.log" && ! grep -qx after "$out/frozen.log" ||
        fail 'grew a frozen array'
fi
echo 'array.reserve: contents, pressure collection, retained capacity, bounds and mutation rules pass'

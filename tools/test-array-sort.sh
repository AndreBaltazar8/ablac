#!/usr/bin/env bash
# array.sorted / sortedBy and sortedStrings against reference insertion sorts over empty, short, long, sorted, reversed, equal-heavy and random inputs; stability and an unchanged input are checked. Usage: tools/test-array-sort.sh [compiler]
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/array-sort
rm -rf "$out"
mkdir -p "$out"
"$compiler" build tests/cases/array-sort/main.ab -o "$out/test" --no-cache
result=$("$out/test") || { echo "array-sort: $result" >&2; exit 1; }
[[ $result == 'array-sort ok'* ]] || { echo "array-sort: $result" >&2; exit 1; }
echo "ok   $result"

# Calls through a fixed parameter keep the ordinary wrapper, including
# evaluation order, allocation, traps and roots. Open targets still dispatch.
fail() { echo "array-sort: $*" >&2; exit 1; }
callbacks=tests/cases/array-sort/callbacks
for test in ties helper relay address changed two default trap; do
    "$compiler" --emit-llvm "$callbacks/$test.ab" > "$out/$test.ll"
    test -s "$out/$test.ll" || fail "$test emitted no LLVM IR"
    case "$test" in
        ties|helper|relay|trap)
            if grep -Fq 'call void @abla_llvm_call_indirect(' "$out/$test.ll"; then
                fail "known callback still dispatches in $test"
            fi ;;
        *) grep -Fq 'call void @abla_llvm_call_indirect(' "$out/$test.ll" || fail "$test lost callback dispatch" ;;
    esac
    "$compiler" build "$callbacks/$test.ab" -o "$out/$test" --no-cache
done
[[ $("$out/ties") == '15 12 9 6 3 0 16 13 10 7 4 1 14 11 8 5 2 ' ]] || fail "ties gave the wrong result"
[[ $(ABLA_GC_STRESS=1 ABLA_GC_POISON=1 "$out/helper") == '0 3 6 9 12 15 1 4 7 10 13 16 2 5 8 11 14 ' ]] || fail "helper gave the wrong result"
[[ $("$out/relay") == 42 ]] || fail "relay gave the wrong result"
[[ $("$out/address") == '42 37' ]] || fail "address gave the wrong result"
[[ $("$out/default") == '42 37' ]] || fail "default gave the wrong result"
[[ $("$out/two") == '1 9' ]] || fail "two gave the wrong result"
prefix='1<7 3<7 3<1 5<7 5<3 6<7 6<5 8<7 2<8 2<7 2<6 2<5 2<3 2<1 4<8 4<7 4<6 4<5 4<3 9<1 '
[[ $("$out/changed") == "${prefix}9<2 9<3 9<4 9<5 9<6 9<7 9<8 27 27 1 9" ]] || fail "changed gave the wrong result"
if "$out/trap" > "$out/log" 2> "$out/err"; then
    fail "trap returned normally"
else
    [[ $? == 101 ]] || fail "trap changed panic status"
fi
[[ $(cat "$out/log") == "$prefix" ]] || fail "trap changed comparison order"
grep -Fxq 'panic: stop' "$out/err" || fail "trap changed panic message"
echo 'ok   callback identity, order, mutation and trap'

# Catch panics in a comparator, transform and key selector, inspect the source, then sort again.
lib=$out/libsort.so
if [[ $(uname -s) == Darwin ]]; then lib=$out/libsort.dylib; fi
for mode in --fast ""; do
    "$compiler" build tests/cases/array-sort/keys.ab $mode -o "$out/keys" --no-cache
    result=$("$out/keys") || fail "sortedByKey (${mode:-release}): $result"
    [[ $result == "sorted keys ok"* ]] || fail "sortedByKey (${mode:-release}): $result"
done
"$compiler" build tests/cases/array-sort/collect.ab --emit shared-library -o "$lib"
clang tests/cases/array-sort/collect.c "$lib" -Wl,-rpath,"$PWD/$out" -o "$out/collect"
ABLA_GC_STRESS=1 ABLA_GC_POISON=1 "$out/collect" || fail "collection and caught callback panics"
echo 'ok   copies survive collection and caught callback panics'

for mode in "" --fast; do
    "$compiler" build tests/cases/array-sort/roots.ab $mode -o "$out/roots"
    [[ $(ABLA_GC_STRESS=1 ABLA_GC_POISON=1 "$out/roots") == 'roots ok' ]] ||
        fail "sort roots, float and boxed slots (${mode:-optimized})"
done

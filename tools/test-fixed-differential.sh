#!/usr/bin/env bash
# Each line also checks shortest text for the double and a widened binary32.
# abla/float/fixed's f64Fixed against JavaScript's Number#toFixed (tools/fuzz/fixed-differential.mjs): any bit pattern, halves and other
# exact ties, decimal fractions that round badly (1.005, 8.345), integers, subnormals, the range's ends and the values around 1e21, with 0 to
# 20 decimals; NaN, the infinities and 1e21 and more as f64Text writes them.
# `tools/test-fixed-differential.sh COMPILER [SEEDS [COUNT]]` (SEEDS as FIRST-LAST).
set -euo pipefail
compiler=${1:-build/ablac}
seeds=${2:-1-3}
count=${3:-6000}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
command -v node > /dev/null || { echo 'fixed differential: no node' >&2; exit 1; }
out=build/fixed-differential
rm -rf "$out"
mkdir -p "$out"
"$compiler" build tests/cases/fixed-differential/main.ab -o "$out/abla" --no-cache > "$out/build.log" 2>&1 ||
    { cat "$out/build.log" >&2; echo 'fixed differential: did not build' >&2; exit 1; }
first=${seeds%-*} last=${seeds#*-}
total=0
for ((seed = first; seed <= last; seed++)); do
    node tools/fuzz/fixed-differential.mjs cases "$seed" "$count" > "$out/cases-$seed.txt"
    node tools/fuzz/fixed-differential.mjs expected "$seed" "$count" > "$out/node-$seed.txt"
    "$out/abla" < "$out/cases-$seed.txt" > "$out/abla-$seed.txt"
    [[ $(wc -l < "$out/abla-$seed.txt") == "$count" ]] || { echo "fixed differential: seed $seed: $(wc -l < "$out/abla-$seed.txt") answers for $count cases" >&2; exit 1; }
    if ! node tools/fuzz/fixed-differential.mjs compare "$out/cases-$seed.txt" "$out/node-$seed.txt" "$out/abla-$seed.txt" > "$out/differences-$seed.txt"; then
        cat "$out/differences-$seed.txt" >&2
        echo "fixed differential: seed $seed differs from Node" >&2
        exit 1
    fi
    total=$((total + count))
done
echo "fixed differential: $total cases (seeds $seeds), every answer equal to Node's"

#!/usr/bin/env bash
# f64Parse against Node's Number() on decimal texts with long, large, signed and leading-zero exponents, and exponents beyond an int
# (tools/fuzz/float-exponent-differential.mjs: 13 exponents that cancel up to a million digits, in three shifts each, 960 exponent shapes, 400
# random texts). Each answer must be Number()'s bits.
# `tools/test-float-exponent-differential.sh COMPILER [SEEDS]` (SEEDS as FIRST-LAST, default 1-2).
set -euo pipefail
compiler=${1:-build/ablac}
seeds=${2:-1-2}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
command -v node > /dev/null || { echo 'float exponent differential: no node' >&2; exit 1; }
node tools/gen-f64-powers.mjs
out=build/float-exponent-differential
rm -rf "$out"
mkdir -p "$out"
"$compiler" build tests/cases/float-exponent-differential/main.ab -o "$out/abla" --no-cache > "$out/build.log" 2>&1 ||
    { cat "$out/build.log" >&2; echo 'float exponent differential: did not build' >&2; exit 1; }
first=${seeds%-*} last=${seeds#*-}
total=0
for ((seed = first; seed <= last; seed++)); do
    node tools/fuzz/float-exponent-differential.mjs cases "$seed" > "$out/cases-$seed.txt"
    node tools/fuzz/float-exponent-differential.mjs expected "$seed" > "$out/node-$seed.txt"
    "$out/abla" < "$out/cases-$seed.txt" > "$out/abla-$seed.txt"
    count=$(wc -l < "$out/node-$seed.txt")
    [[ $(wc -l < "$out/abla-$seed.txt") == "$count" ]] || { echo "float exponent differential: seed $seed: $(wc -l < "$out/abla-$seed.txt") answers for $count cases" >&2; exit 1; }
    if ! cmp -s "$out/abla-$seed.txt" "$out/node-$seed.txt"; then
        paste -d '|' "$out/abla-$seed.txt" "$out/node-$seed.txt" | awk -F'|' '$1 != $2 { print NR ": abla " $1 ", node " $2 }' | head -10 >&2
        echo "float exponent differential: seed $seed differs from Node" >&2
        exit 1
    fi
    total=$((total + count))
done
echo "float exponent differential: $total cases (seeds $seeds), every answer equal to Number()'s"

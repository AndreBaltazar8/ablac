#!/usr/bin/env bash
# abla/text and abla/json against Node (tools/fuzz/text-differential.mjs): split, splitWhitespace, replace, indexOf (empty needles, `from` at
# and past the ends), lastIndexOf, contains, startsWith, endsWith, trim (ASCII whitespace only), case mapping (ASCII only), join,
# padStart, padEnd, repeat, percent encoding and decoding, UTF-8 validation, utf8Info, code point counts, positions, offsets and
# slices across invalid sequences, utf8Encode and utf8DecodeAt, on random byte strings mixing ASCII, whitespace look-alikes,
# valid UTF-8 at each length edge and invalid UTF-8; and jsonParse (JSON.parse's limits) of random JSON texts with every
# escape, lone surrogates, number spellings at the int and double edges, nesting at the 256-level limit and damage, and
# jsonStringify of strings and doubles; removePrefix, removeSuffix (and their OrNull forms), substringBefore, substringAfter (and the Last forms, with and without `missing`) and splitOnce; and abla/array/query's filter, count, firstOrNull, indexOfFirst, sum (int and f64), sumOf, maxOf, minOf and their OrNull forms on int64, f64 and string arrays (wrapping sums, empty and one-element arrays). Every answer must equal Node's (a double: read back as the same double). `tools/test-text-differential.sh COMPILER [SEEDS [COUNT]]` (SEEDS as FIRST-LAST).
set -euo pipefail
compiler=${1:-build/ablac}
seeds=${2:-1-3}
count=${3:-6200}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
command -v node > /dev/null || { echo 'text differential: no node' >&2; exit 1; }
out=build/text-differential
rm -rf "$out"
mkdir -p "$out"
"$compiler" build tests/cases/text-differential/main.ab -o "$out/abla" --no-cache > "$out/build.log" 2>&1 ||
    { cat "$out/build.log" >&2; echo 'text differential: did not build' >&2; exit 1; }
first=${seeds%-*} last=${seeds#*-}
total=0
for ((seed = first; seed <= last; seed++)); do
    node tools/fuzz/text-differential.mjs cases "$seed" "$count" > "$out/cases-$seed.txt"
    node tools/fuzz/text-differential.mjs expected "$seed" "$count" > "$out/node-$seed.txt"
    "$out/abla" < "$out/cases-$seed.txt" > "$out/abla-$seed.txt"
    [[ $(wc -l < "$out/abla-$seed.txt") == "$count" ]] || { echo "text differential: seed $seed: $(wc -l < "$out/abla-$seed.txt") answers for $count cases" >&2; exit 1; }
    if ! node tools/fuzz/text-differential.mjs compare "$out/cases-$seed.txt" "$out/node-$seed.txt" "$out/abla-$seed.txt" > "$out/differences-$seed.txt"; then
        cat "$out/differences-$seed.txt" >&2
        echo "text differential: seed $seed differs from Node" >&2
        exit 1
    fi
    total=$((total + count))
done
echo "text differential: $total cases (seeds $seeds), every answer equal to Node's"

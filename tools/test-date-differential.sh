#!/usr/bin/env bash
# abla/date against JavaScript's Date (tools/fuzz/date-differential.mjs): utcDate's fields, utcIso8601, httpDate (years 0000 to
# 9999), utcMilliseconds, dayOfYear, dateLeapYear and dateDaysInMonth over Date's whole range (+-8.64e15 ms, weighted to the
# days around 1970, year 0, leap days and year 10000), and utcIso8601Parse and httpDateParse on texts Date wrote, damaged at
# a random place (parsing by abla/date's documented grammar, the value Date's).
# `tools/test-date-differential.sh COMPILER [SEEDS [COUNT]]` (SEEDS as FIRST-LAST).
set -euo pipefail
compiler=${1:-build/ablac}
seeds=${2:-1-3}
count=${3:-6200}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
command -v node > /dev/null || { echo 'date differential: no node' >&2; exit 1; }
out=build/date-differential
rm -rf "$out"
mkdir -p "$out"
"$compiler" build tests/cases/date-differential/main.ab -o "$out/abla" --no-cache > "$out/build.log" 2>&1 ||
    { cat "$out/build.log" >&2; echo 'date differential: did not build' >&2; exit 1; }
first=${seeds%-*} last=${seeds#*-}
total=0
for ((seed = first; seed <= last; seed++)); do
    node tools/fuzz/date-differential.mjs cases "$seed" "$count" > "$out/cases-$seed.txt"
    node tools/fuzz/date-differential.mjs expected "$seed" "$count" > "$out/node-$seed.txt"
    "$out/abla" < "$out/cases-$seed.txt" > "$out/abla-$seed.txt"
    [[ $(wc -l < "$out/abla-$seed.txt") == "$count" ]] || { echo "date differential: seed $seed: $(wc -l < "$out/abla-$seed.txt") answers for $count cases" >&2; exit 1; }
    if ! node tools/fuzz/date-differential.mjs compare "$out/cases-$seed.txt" "$out/node-$seed.txt" "$out/abla-$seed.txt" > "$out/differences-$seed.txt"; then
        cat "$out/differences-$seed.txt" >&2
        echo "date differential: seed $seed differs from Node" >&2
        exit 1
    fi
    total=$((total + count))
done
echo "date differential: $total cases (seeds $seeds), every answer equal to Node's"

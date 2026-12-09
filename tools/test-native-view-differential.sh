#!/usr/bin/env bash
# The checked accessors of NativeByteBuffer, NativeView and FileMap against a DataView (tools/fuzz/native-view-differential.mjs): loads and
# stores of 8 to 64 bits, signed, unsigned and float (by bits), at offsets inside, at and past the end, negative and near 2^63, on an open
# buffer, a view, a closed buffer and a mapped file; Abla's rule (a load outside reads 0, a store outside returns false and writes nothing).
# `tools/test-native-view-differential.sh COMPILER [SEEDS [COUNT]]` (SEEDS as FIRST-LAST).
set -euo pipefail
compiler=${1:-build/ablac}
seeds=${2:-1-3}
count=${3:-4000}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
command -v node > /dev/null || { echo 'native view differential: no node' >&2; exit 1; }
out=build/native-view-differential
rm -rf "$out"
mkdir -p "$out/files"
"$compiler" build tests/cases/native-view-differential/main.ab -o "$out/abla" --no-cache > "$out/build.log" 2>&1 ||
    { cat "$out/build.log" >&2; echo 'native view differential: did not build' >&2; exit 1; }
first=${seeds%-*} last=${seeds#*-}
total=0
for ((seed = first; seed <= last; seed++)); do
    node tools/fuzz/native-view-differential.mjs cases "$seed" "$count" > "$out/cases-$seed.txt"
    node tools/fuzz/native-view-differential.mjs expected "$seed" "$count" > "$out/node-$seed.txt"
    NATIVE_VIEW_DIFFERENTIAL_ROOT="$PWD/$out/files" "$out/abla" < "$out/cases-$seed.txt" > "$out/abla-$seed.txt"
    [[ $(wc -l < "$out/abla-$seed.txt") == "$count" ]] || { echo "native view differential: seed $seed: $(wc -l < "$out/abla-$seed.txt") answers for $count cases" >&2; exit 1; }
    if ! node tools/fuzz/native-view-differential.mjs compare "$out/cases-$seed.txt" "$out/node-$seed.txt" "$out/abla-$seed.txt" > "$out/differences-$seed.txt"; then
        cat "$out/differences-$seed.txt" >&2
        echo "native view differential: seed $seed differs from the DataView" >&2
        exit 1
    fi
    total=$((total + count))
done
echo "native view differential: $total cases (seeds $seeds), every answer equal to the DataView's"

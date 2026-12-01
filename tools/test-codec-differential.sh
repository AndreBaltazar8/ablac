#!/usr/bin/env bash
# The stdlib's byte codecs against Node (tools/fuzz/codec-differential.mjs): base64Encode, base64Decode and
# base64DecodeOrNull, hexEncode, hexDecode and hexDecodeOrNull, jwtBase64UrlEncode and jwtBase64UrlDecode, and pemBase64Decode, on
# random bytes and on valid encodings (past the runtime's 32-byte vector paths) damaged at a random place. Encoders must give
# Buffer's text; decoders must refuse exactly the inputs their documented rule refuses and otherwise give Buffer's bytes.
# `tools/test-codec-differential.sh COMPILER [SEEDS [COUNT]]` (SEEDS as FIRST-LAST).
set -euo pipefail
compiler=${1:-build/ablac}
seeds=${2:-1-3}
count=${3:-6200}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
command -v node > /dev/null || { echo 'codec differential: no node' >&2; exit 1; }
out=build/codec-differential
rm -rf "$out"
mkdir -p "$out"
"$compiler" build tests/cases/codec-differential/main.ab -o "$out/abla" --no-cache > "$out/build.log" 2>&1 ||
    { cat "$out/build.log" >&2; echo 'codec differential: did not build' >&2; exit 1; }
first=${seeds%-*} last=${seeds#*-}
total=0
for ((seed = first; seed <= last; seed++)); do
    node tools/fuzz/codec-differential.mjs cases "$seed" "$count" > "$out/cases-$seed.txt"
    node tools/fuzz/codec-differential.mjs expected "$seed" "$count" > "$out/node-$seed.txt"
    "$out/abla" < "$out/cases-$seed.txt" > "$out/abla-$seed.txt"
    [[ $(wc -l < "$out/abla-$seed.txt") == "$count" ]] || { echo "codec differential: seed $seed: $(wc -l < "$out/abla-$seed.txt") answers for $count cases" >&2; exit 1; }
    if ! node tools/fuzz/codec-differential.mjs compare "$out/cases-$seed.txt" "$out/node-$seed.txt" "$out/abla-$seed.txt" > "$out/differences-$seed.txt"; then
        cat "$out/differences-$seed.txt" >&2
        echo "codec differential: seed $seed differs from Node" >&2
        exit 1
    fi
    total=$((total + count))
done
echo "codec differential: $total cases (seeds $seeds), every answer equal to Node's"

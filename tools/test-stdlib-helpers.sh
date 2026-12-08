#!/usr/bin/env bash
# The array helpers (filter, count, firstOrNull, indexOfFirst, sum, sumOf, maxOf, minOf) and the text helpers (removePrefix, removeSuffix,
# substringBefore/After, splitOnce) print what they should, with no import (tests/cases/parity/array-helpers.ab and text-helpers.ab hold the
# programs; the parity run checks `#` against run time, this the values),.
# Usage: tools/test-stdlib-helpers.sh [compiler]
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/stdlib-helpers
rm -rf "$out"
mkdir -p "$out"
run() {
    local name=$1 expected=$2
    { echo 'import "abla/io"'; cat "tests/cases/parity/$name.ab"; echo 'fun main { println(parityValue()) }'; } > "$out/$name.ab"
    "$compiler" build "$out/$name.ab" --fast --no-cache -o "$out/$name" > "$out/$name.log" 2>&1 || { cat "$out/$name.log" >&2; echo "stdlib helpers: $name did not build" >&2; exit 1; }
    local got
    got=$("$out/$name")
    [[ $got == "$expected" ]] || { echo "got: $got" >&2; echo "stdlib helpers: $name printed something else than: $expected" >&2; exit 1; }
}
run array-helpers '2 b 2 b 2 -1 18 4 6 8 4 -1 -1 0'
run text-helpers 'int abc file k v=w k=v w none name ada=lovelace true'
echo 'stdlib helpers: filter, count, firstOrNull, indexOfFirst, sum, sumOf, maxOf, minOf, removePrefix, substringBefore and splitOnce give the expected values'

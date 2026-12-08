#!/usr/bin/env bash
# A `Map()` with no type written: a local takes its types from its first `set` (tests/cases/map-inferred/main.ab, natively in release and
# --fast; tests/cases/modules/map-inferred.ab has its interp/jit/auto rows in tests/cases/parity/expected-pass.txt), and one given where a type is
# declared takes that. Read before any `set`, or first set to `null`, it is `map.untyped`, whose help writes the type out.
set -euo pipefail
compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cases="$project_root/tests/cases/map-inferred"
output_directory="$project_root/build/map-inferred"
mkdir -p "$output_directory"
fail() { echo "map-inferred: $1"; [[ -f ${2:-} ]] && cat "$2"; exit 1; }
for mode in release fast; do
    flags=()
    [[ $mode == fast ]] && flags=(--fast)
    "$compiler" build "$cases/main.ab" -o "$output_directory/main-$mode" "${flags[@]}" > "$output_directory/main-$mode.log" 2>&1 ||
        fail "main ($mode) did not build" "$output_directory/main-$mode.log"
    set +e
    output=$("$output_directory/main-$mode")
    status=$?
    set -e
    [[ $status -eq 42 && $output == '2 seven - 0 0 1' ]] || fail "main ($mode): $status, $output"
done
for fixture in invalid-read-first invalid-null-first; do
    set +e
    "$compiler" build "$cases/$fixture.ab" -o "$output_directory/$fixture" > "$output_directory/$fixture.log" 2>&1
    status=$?
    set -e
    [[ $status -ne 0 ]] && grep -q 'map.untyped: give it its types, as in Map<string, int>()' "$output_directory/$fixture.log" ||
        fail "$fixture was not refused with map.untyped" "$output_directory/$fixture.log"
done
echo "map-inferred: a local Map() takes its types from its first set, one given where a type is declared takes that; read first or set to null it is map.untyped"

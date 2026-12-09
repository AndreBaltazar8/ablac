#!/usr/bin/env bash
# An empty `[]` local with no type written takes its element type from its first `append` (tests/cases/array-inferred/main.ab, natively in release and
# --fast; tests/cases/modules/array-inferred.ab has its interp/jit/auto rows in tests/cases/parity/expected-pass.txt), as a `Map()` local does from its
# first `set`. Read before the first append, or read by a lambda made before it, the element type is still unknown (arithmetic.type ... unknown); a value of
# another type after the first append is append.value.
set -euo pipefail
compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cases="$project_root/tests/cases/array-inferred"
output_directory="$project_root/build/array-inferred"
mkdir -p "$output_directory"
fail() { echo "array-inferred: $1"; [[ -f ${2:-} ]] && cat "$2"; exit 1; }
for mode in release fast; do
    flags=()
    [[ $mode == fast ]] && flags=(--fast)
    "$compiler" build "$cases/main.ab" -o "$output_directory/main-$mode" "${flags[@]}" > "$output_directory/main-$mode.log" 2>&1 ||
        fail "main ($mode) did not build" "$output_directory/main-$mode.log"
    set +e
    output=$("$output_directory/main-$mode")
    status=$?
    set -e
    [[ $status -eq 42 && $output == 'ba 3 200 2.5 4 0 3 one x n0,n1,n2' ]] || fail "main ($mode): $status, $output"
done
for fixture in invalid-read-first invalid-lambda-first invalid-mixed; do
    set +e
    "$compiler" build "$cases/$fixture.ab" -o "$output_directory/$fixture" > "$output_directory/$fixture.log" 2>&1
    status=$?
    set -e
    expected='unknown'
    [[ $fixture == invalid-mixed ]] && expected='append.value'
    [[ $status -ne 0 ]] && grep -q "$expected" "$output_directory/$fixture.log" ||
        fail "$fixture was not refused with $expected" "$output_directory/$fixture.log"
done
echo "array-inferred: a local [] takes its element type from its first append; read first, or read by an earlier lambda, it has none; another type after it is refused"

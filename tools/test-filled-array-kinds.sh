#!/usr/bin/env bash
# filledArray with every element kind it accepts (tests/cases/modules/filled-array-kinds.ab), built in release and --fast: dense
# ints and floats (a zero word cleared in one pass, other words stored, -0.0 not taken for zero) and the kinds copied as values
# (sized ints, chars, bools, static, built and long strings). Each array reads back as filled; the program exits 42.
set -euo pipefail

compiler=${1:-build/ablac.bin}
[[ $compiler == /* ]] || compiler=$PWD/$compiler
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/filled-array-kinds"
mkdir -p "$output_directory"
for mode in release fast; do
    flags=()
    [[ $mode == fast ]] && flags=(--fast)
    "$compiler" build "$project_root/tests/cases/modules/filled-array-kinds.ab" -o "$output_directory/main-$mode" "${flags[@]}"
    set +e
    output=$("$output_directory/main-$mode")
    status=$?
    set -e
    [[ $status -eq 42 && $output == abcdefghijklmn ]] ||
        { echo "filled array kinds ($mode): exited $status and printed $output, not 42 and abcdefghijklmn" >&2; exit 1; }
done
echo "filled array kinds: every element kind reads back as filled, in release and --fast builds"

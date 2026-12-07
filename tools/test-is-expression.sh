#!/usr/bin/env bash
# `value is Type` as an expression, and the bare generic form (`result is Ok`): the class test and the type seen where it holds
# (tests/cases/is-expression/main.ab, bare.ab: the same total natively, release and --fast; interp/jit/auto rows for the module case
# tests/cases/modules/is-expression.ab are in tests/cases/parity/expected-pass.txt). A type the value can't be, and a use of the type where
# the test does not hold, are refused; a bare class with nothing to take its arguments from is refused.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cases="$project_root/tests/cases/is-expression"
output_directory="$project_root/build/is-expression"
mkdir -p "$output_directory"

check_output() {
    local name=$1
    local expected=$2
    for mode in release fast; do
        flags=()
        [[ $mode == fast ]] && flags=(--fast)
        "$compiler" build "$cases/$name.ab" -o "$output_directory/$name-$mode" "${flags[@]}"
        output=$("$output_directory/$name-$mode")
        [[ $output == "$expected" ]] || { echo "is expression: $name ($mode): $output, expected $expected" >&2; exit 1; }
    done
}
check_output main '4427 false true 4'
check_output dispatch '42000 0 disc figure 2 1 21000 -1 disc'
check_output bare '21 -1 false true - n 42 0 true false 7'

check_rejected() {
    local fixture=$1
    local expected=$2
    set +e
    "$compiler" build "$cases/$fixture.ab" -o "$output_directory/$fixture" > "$output_directory/$fixture.err" 2>&1
    local status=$?
    set -e
    [[ $status -ne 0 ]] && grep -Fq "$expected" "$output_directory/$fixture.err" ||
        { echo "is expression: $fixture was not rejected with $expected" >&2; cat "$output_directory/$fixture.err" >&2; exit 1; }
    [[ $(grep -c '^error\[' "$output_directory/$fixture.err") -eq 1 ]] ||
        { echo "is expression: $fixture gave more than one error" >&2; cat "$output_directory/$fixture.err" >&2; exit 1; }
}
check_rejected invalid-not-a-subtype 'interface.cast@'
check_rejected invalid-no-cast-after 'member:Shape.r'
check_rejected invalid-bare-unrelated 'generic.cast-arguments:Box'
echo "is expression: \`x is T\` tests the class and casts where it holds, bare \`is Ok\` takes the value's arguments; the wrong uses are refused"

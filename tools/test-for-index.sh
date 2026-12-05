#!/usr/bin/env bash
# `for (i, x in xs)`: the accepted forms run in tests/cases/modules/for-index.ab (interp/jit/auto rows in
# tests/cases/parity/expected-pass.txt); here each refused form is rejected with its own error.
set -euo pipefail
compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/for-index"
mkdir -p "$output_directory"

fixtures=(
    invalid-same-name
    invalid-three-names
    invalid-assign-index
    invalid-assign-element
    invalid-map-source
    invalid-parenthesised
    invalid-index-after
    invalid-index-string
    invalid-counter-name
)
diagnostics=(
    'E_PARSE_FOR_BINDINGS'
    'E_PARSE_FOR_BINDINGS'
    'assignment.immutable'
    'assignment.immutable'
    'for.source'
    'E_PARSE_EXPECTED_TOKEN'
    'identifier:i'
    'local.initializer:s'
    'identifier:__abla_index_0'
)
index=0
while [[ $index -lt ${#fixtures[@]} ]]; do
    fixture=${fixtures[$index]}
    expected=${diagnostics[$index]}
    output="$output_directory/$fixture"
    rm -f "$output"
    set +e
    "$compiler" build "$project_root/tests/cases/for-index/$fixture.ab" -o "$output" >"$output.out" 2>"$output.err"
    status=$?
    set -e
    if [[ $status -ne 1 ]] || ! grep -Fq "$expected" "$output.err"; then
        echo "for index: $fixture was not rejected with $expected" >&2
        sed -n '1,40p' "$output.err" >&2
        exit 1
    fi
    [[ ! -e $output ]] || exit 1
    index=$((index + 1))
done
echo "for index: ${#fixtures[@]} refused forms rejected"

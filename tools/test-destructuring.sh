#!/usr/bin/env bash
# Destructuring (`val (a, b) = value`, `for ((a, b) in values)`): the accepted forms run in tests/cases/modules/destructuring.ab (interp/jit/auto rows in
# tests/cases/parity/expected-pass.txt); here each refused form is rejected with its own error.
set -euo pipefail
compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/destructuring"
mkdir -p "$output_directory"

fixtures=(
    invalid-arity
    invalid-not-class
    invalid-resource
    invalid-one-name
    invalid-no-value
    invalid-unknown-type
    invalid-nullable
    invalid-nested
    invalid-typed-name
    invalid-top-level
    invalid-index-after-pattern
    invalid-range
    invalid-for-slip
)
diagnostics=(
    '`Span` has 2 fields and the pattern names 3'
    'is not a class'
    'a resource cannot be destructured yet'
    'E_PARSE_DESTRUCTURE_NAMES'
    'E_PARSE_DESTRUCTURE_VALUE'
    'is not a class'
    'it can be null'
    'E_PARSE_DESTRUCTURE_NESTED'
    'E_PARSE_DESTRUCTURE_TYPE'
    'E_PARSE_DESTRUCTURE_SCOPE'
    'the index of a `for` comes first'
    'have no fields to take apart'
    'for the position and the element write `for (i, x in xs)`'
)
index=0
while [[ $index -lt ${#fixtures[@]} ]]; do
    fixture=${fixtures[$index]}
    expected=${diagnostics[$index]}
    output="$output_directory/$fixture"
    rm -f "$output"
    set +e
    "$compiler" build "$project_root/tests/cases/destructuring/$fixture.ab" -o "$output" >"$output.out" 2>"$output.err"
    status=$?
    set -e
    if [[ $status -ne 1 ]] || ! grep -Fq "$expected" "$output.err"; then
        echo "destructuring: $fixture was not rejected with: $expected" >&2
        sed -n '1,40p' "$output.err" >&2
        exit 1
    fi
    [[ ! -e $output ]] || exit 1
    index=$((index + 1))
done
# One error for a pattern, whatever the number of its names, and no follow-up error for a use of them.
count=$(grep -c 'error\[' "$output_directory/invalid-arity.err" || true)
[[ $count -le 2 ]] || { echo "destructuring: a refused pattern has $count errors" >&2; cat "$output_directory/invalid-arity.err" >&2; exit 1; }
count=$(grep -c 'error\[' "$output_directory/invalid-for-slip.err" || true)
[[ $count -eq 1 ]] || { echo "destructuring: the for-slip has $count errors" >&2; cat "$output_directory/invalid-for-slip.err" >&2; exit 1; }
# The accepted forms that need their own build: a class named like the library's, two modules with one generic class name, a map of nullable values, a pattern over a name of an earlier one.
for fixture in ok-own-pair ok-nullable-entries ok-chained same-name/main; do
    output="$output_directory/${fixture//\//-}"
    "$compiler" build "$project_root/tests/cases/destructuring/$fixture.ab" -o "$output" >"$output.out" 2>&1 ||
        { echo "destructuring: $fixture did not build" >&2; sed -n '1,20p' "$output.out" >&2; exit 1; }
    status=0
    "$project_root/tools/run-limited.sh" "$output" >"$output.run" 2>&1 || status=$?
    [[ $status -eq 42 ]] || { echo "destructuring: $fixture exited $status" >&2; cat "$output.run" >&2; exit 1; }
done
echo "destructuring: ${#fixtures[@]} refused forms rejected"

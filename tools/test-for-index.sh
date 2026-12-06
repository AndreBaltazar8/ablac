#!/usr/bin/env bash
# `for (i, x in xs)`: the accepted forms run in tests/cases/modules/for-index.ab (interp/jit/auto rows in
# tests/cases/parity/expected-pass.txt); here each refused form is rejected with its own error (a parenthesised pair is a destructuring of the
# element, which an int is not: tests/cases/modules/destructuring.ab has the accepted `for (i, (a, b) in xs)`).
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
    invalid-step-alone
    invalid-downto-after-range
    invalid-step-zero
    invalid-step-negative
    invalid-downto-value
    invalid-counter-name
)
diagnostics=(
    'E_PARSE_FOR_BINDINGS'
    'E_PARSE_FOR_BINDINGS'
    'assignment.immutable'
    'assignment.immutable'
    'for.source'
    'is not a class'
    'identifier:i'
    'local.initializer:s'
    'E_PARSE_FOR_STEP'
    'E_PARSE_FOR_RANGE'
    'a `step` is a whole number of 1 or more'
    'a `step` is a whole number of 1 or more'
    'go after the range of a `for`'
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
# A step that is not a literal and is below 1 stops the program when the loop starts.
"$compiler" build "$project_root/tests/cases/for-index/step-runtime-zero.ab" -o "$output_directory/step-zero" > "$output_directory/step-zero.out" 2>&1 ||
    { echo "for index: the zero-step program did not build" >&2; sed -n '1,20p' "$output_directory/step-zero.out" >&2; exit 1; }
set +e
"$project_root/tools/run-limited.sh" "$output_directory/step-zero" > "$output_directory/step-zero.run" 2>&1
status=$?
set -e
[[ $status -eq 101 ]] && grep -Fq 'panic: a step is a whole number of 1 or more, got 0' "$output_directory/step-zero.run" ||
    { echo "for index: a zero step exited $status and said:" >&2; cat "$output_directory/step-zero.run" >&2; exit 1; }
# A range of 2^63 elements or more stops the program when the loop starts, instead of running none (a step of 1 as well as downTo).
for fixture in range-too-long range-too-long-step; do
    "$compiler" build "$project_root/tests/cases/for-index/$fixture.ab" -o "$output_directory/$fixture" > "$output_directory/$fixture.out" 2>&1 ||
        { echo "for index: $fixture did not build" >&2; sed -n '1,20p' "$output_directory/$fixture.out" >&2; exit 1; }
    set +e
    "$project_root/tools/run-limited.sh" "$output_directory/$fixture" > "$output_directory/$fixture.run" 2>&1
    status=$?
    set -e
    [[ $status -eq 101 ]] && grep -Fq "panic: a range of 9223372036854775808 or more elements can't be looped over" "$output_directory/$fixture.run" ||
        { echo "for index: $fixture exited $status and said:" >&2; cat "$output_directory/$fixture.run" >&2; exit 1; }
done
echo "for index: ${#fixtures[@]} refused forms rejected"

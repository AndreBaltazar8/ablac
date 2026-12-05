#!/usr/bin/env bash
# Enums (`enum Button { Sm, Md = 5 }`): the accepted forms run in tests/cases/modules/enums.ab (interp/jit/auto rows in
# tests/cases/parity/expected-pass.txt); here each refused form is rejected with its own error.
set -euo pipefail
compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/enums"
mkdir -p "$output_directory"

fixtures=(
    invalid-empty
    invalid-duplicate-value
    invalid-duplicate-implicit
    invalid-duplicate-name
    invalid-range
    invalid-range-next
    invalid-underlying
    invalid-data
    invalid-value
    invalid-from-value-name
    invalid-non-exhaustive
    invalid-duplicate-arm
    invalid-construct
    invalid-order
    invalid-int-compare
    invalid-unknown-variant
    invalid-from-value-argument
    invalid-int-argument
    invalid-nullable-when
)
diagnostics=(
    'E_PARSE_ENUM_EMPTY'
    'E_PARSE_ENUM_DUPLICATE_VALUE'
    'E_PARSE_ENUM_DUPLICATE_VALUE'
    'E_PARSE_ENUM_DUPLICATE_NAME'
    'E_PARSE_ENUM_RANGE'
    'E_PARSE_ENUM_RANGE'
    'E_PARSE_ENUM_UNDERLYING'
    'E_PARSE_ENUM_VARIANT_DATA'
    'E_PARSE_ENUM_VALUE'
    'E_PARSE_ENUM_VARIANT'
    'when.non-exhaustive:Button'
    'when.duplicate:integer:0'
    'enum.construct:Button'
    'enum.order:<'
    'enum.compare:Button:i64'
    'enum.variant:Button.Large'
    'function.argument:__abla_enum_from_Button'
    'EXPECT_SEMANTIC'
    'when.non-exhaustive'
)
index=0
while [[ $index -lt ${#fixtures[@]} ]]; do
    fixture=${fixtures[$index]}
    expected=${diagnostics[$index]}
    output="$output_directory/$fixture"
    rm -f "$output"
    set +e
    "$compiler" build "$project_root/tests/cases/enums/$fixture.ab" -o "$output" >"$output.out" 2>"$output.err"
    status=$?
    set -e
    if [[ $expected == EXPECT_SEMANTIC ]]; then expected='error[E_SEMANTIC]'; fi
    if [[ $status -ne 1 ]] || ! grep -Fq "$expected" "$output.err"; then
        echo "enums: $fixture was not rejected with $expected" >&2
        sed -n '1,40p' "$output.err" >&2
        exit 1
    fi
    [[ ! -e $output ]] || exit 1
    index=$((index + 1))
done
# A missing variant is named.
"$compiler" build "$project_root/tests/cases/enums/invalid-non-exhaustive.ab" -o "$output_directory/hint" > "$output_directory/hint.out" 2>&1 || true
grep -Fq 'no arm for Ghost, Danger' "$output_directory/hint.out" ||
    { echo "enums: the non-exhaustive refusal does not name the missing variants" >&2; exit 1; }
# In a native signature an enum is its integer type; a generic function passes one through.
"$compiler" build "$project_root/tests/cases/enums/native.ab" -o "$output_directory/native" > "$output_directory/native.out" 2>&1 ||
    { echo "enums: the native case did not build" >&2; sed -n '1,20p' "$output_directory/native.out" >&2; exit 1; }
set +e
"$project_root/tools/run-limited.sh" "$output_directory/native" > "$output_directory/native.run" 2>&1
status=$?
set -e
[[ $status -eq 42 ]] || { echo "enums: the native case exited $status" >&2; cat "$output_directory/native.run" >&2; exit 1; }
echo "enums: ${#fixtures[@]} refused forms rejected"

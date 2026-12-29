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
    invalid-range-i64
    invalid-range-u64
    invalid-after-largest-i64
    invalid-after-largest-u64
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
    'type.constructor-argument:int'
    'EXPECT_SEMANTIC'
    'when.non-exhaustive'
    'E_PARSE_ENUM_RANGE'
    'the number -1 of `A` does not fit `u64`'
    'follows the largest number of `i64`'
    'follows the largest number of `u64`'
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
# A nullable subject is told it needs a null arm.
"$compiler" build "$project_root/tests/cases/enums/invalid-nullable-when.ab" -o "$output_directory/nullhint" > "$output_directory/nullhint.out" 2>&1 || true
grep -Fq 'can be null: add a `null` arm' "$output_directory/nullhint.out" ||
    { echo "enums: the nullable refusal does not ask for a null arm" >&2; exit 1; }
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
# A run of one name is one error for each repeat, not one for each pair of variants.
"$compiler" build "$project_root/tests/cases/enums/invalid-duplicate-run.ab" -o "$output_directory/run" > "$output_directory/run.out" 2>&1 || true
repeats=$(grep -c "^error\[E_PARSE_ENUM_DUPLICATE_NAME\]" "$output_directory/run.out" || true)
[[ $repeats -eq 4 ]] || { echo "enums: a run of five names gave $repeats duplicate errors, not 4" >&2; sed -n "1,20p" "$output_directory/run.out" >&2; exit 1; }
# The refusal of a very long type names its start, not the whole text.
printf "enum E : %0300d { A }\nfun main: int = 0\n" 0 | sed "s/: 0/: A0/" > "$output_directory/long-type.ab"
"$compiler" build "$output_directory/long-type.ab" -o "$output_directory/long-type" > "$output_directory/long-type.out" 2>&1 || true
longest=$(grep "^error\[E_PARSE_ENUM_UNDERLYING\]" "$output_directory/long-type.out" | awk "{ if (length(\$0) > m) m = length(\$0) } END { print m + 0 }")
[[ $longest -gt 0 && $longest -lt 200 ]] || { echo "enums: the refusal of a long type is $longest characters" >&2; sed -n "1,6p" "$output_directory/long-type.out" >&2; exit 1; }

# Preserve both machine records in order, even though only one explanation
# makes sense to a reader.
printf 'enum A { X, Y }\nfun main { A() }\n' > "$output_directory/call.ab"
status=0
"$compiler" --diagnostic-format=legacy --emit-llvm "$output_directory/call.ab" \
    > /dev/null 2> "$output_directory/call.log" || status=$?
[[ $status == 1 ]]
[[ $(grep '^error\[' "$output_directory/call.log") == $'error[E_SEMANTIC]: type.constructor-arity:A\nerror[E_SEMANTIC]: enum.construct:A' ]]
echo "enums: ${#fixtures[@]} refused forms rejected"

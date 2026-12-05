#!/usr/bin/env bash
# Character literals ('a', '\n', '\xFF', '\u{41}') are integer constants of one ASCII byte: the accepted forms run in
# tests/cases/modules/char-literals.ab (with interp/jit/auto rows in tests/cases/parity/expected-pass.txt); here every
# refused form (empty, non-ASCII, longer than one character, a bad escape, a code point above 0x7f, no closing quote)
# is rejected with its own error, and a character arm repeated as a number is a duplicate arm.
set -euo pipefail
compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/character-literals"
mkdir -p "$output_directory"

fixtures=(
    invalid-empty
    invalid-non-ascii
    invalid-length
    invalid-escape
    invalid-wide-escape
    invalid-hex-escape
    invalid-unterminated
    invalid-duplicate-arm
    invalid-narrowing
)
diagnostics=(
    'E_PARSE_CHAR_EMPTY'
    'E_PARSE_CHAR_NON_ASCII'
    'E_PARSE_CHAR_LENGTH'
    'E_PARSE_INVALID_ESCAPE'
    'E_PARSE_CHAR_NON_ASCII'
    'E_PARSE_INVALID_ESCAPE'
    'E_PARSE_CHAR_UNTERMINATED'
    'when.duplicate:integer:97'
    'integer.narrowing'
)
index=0
while [[ $index -lt ${#fixtures[@]} ]]; do
    fixture=${fixtures[$index]}
    expected=${diagnostics[$index]}
    output="$output_directory/$fixture"
    rm -f "$output"
    set +e
    "$compiler" build "$project_root/tests/cases/chars/$fixture.ab" -o "$output" >"$output.out" 2>"$output.err"
    status=$?
    set -e
    if [[ $status -ne 1 ]] || ! grep -Fq "$expected" "$output.err"; then
        echo "character literals: $fixture was not rejected with $expected" >&2
        sed -n '1,40p' "$output.err" >&2
        exit 1
    fi
    [[ ! -e $output ]] || exit 1
    index=$((index + 1))
done

# An apostrophe in a provider body is text, and a literal after the body on its line still is one (abla-site's 404 page).
"$compiler" build "$project_root/tests/cases/chars/provider.ab" -o "$output_directory/provider" > "$output_directory/provider.out" 2>&1 ||
    { echo "character literals: a provider body with apostrophes did not build" >&2; sed -n '1,20p' "$output_directory/provider.out" >&2; exit 1; }
set +e
"$project_root/tools/run-limited.sh" "$output_directory/provider" > "$output_directory/provider.run" 2>&1
status=$?
set -e
[[ $status -eq 42 ]] || { echo "character literals: the provider program exited $status" >&2; cat "$output_directory/provider.run" >&2; exit 1; }

# A non-ASCII refusal names the string to write instead.
"$compiler" build "$project_root/tests/cases/chars/invalid-non-ascii.ab" -o "$output_directory/hint" > "$output_directory/hint.out" 2>&1 || true
grep -Fq 'use a string for non-ASCII text: "é"' "$output_directory/hint.out" ||
    { echo "character literals: the non-ASCII refusal does not suggest the string" >&2; exit 1; }
# A character literal holding a quote or a brace inside interpolations nested past the lexer's limit is skipped over like text:
# one nesting error, nothing else.
for literal in "'}'" "'\"'" "'{'"; do
    {
        printf 'fun main: int = '
        for ((level = 0; level < 1300; level++)); do printf '"${'; done
        printf '%s' "$literal"
        for ((level = 0; level < 1300; level++)); do printf '}"'; done
        printf '\n'
    } > "$output_directory/deep.ab"
    set +e
    "$compiler" build "$output_directory/deep.ab" -o "$output_directory/deep" > "$output_directory/deep.out" 2>&1
    status=$?
    set -e
    [[ $status -eq 1 ]] && [[ $(grep -c '^error' "$output_directory/deep.out") -eq 1 ]] &&
        grep -Fq 'E_PARSE_NESTING' "$output_directory/deep.out" ||
        { echo "character literals: $literal nested 1300 deep was not one nesting error" >&2; sed -n '1,10p' "$output_directory/deep.out" >&2; exit 1; }
done
echo 'character literals: every refused form is rejected with its own error'

#!/usr/bin/env bash
# An interpolation that no `}` closes is one invalid token to the end of the source, whatever is nested in it. Each nested `${` found
# the end again, lexed the rest of the source again and left one more invalid token to the end, and a parameter list keeps each such
# token's text as a parameter's name: 1800 nested `"${` before 400 KB in a parameter list took 16 s and hashed 1800 copies of the 400 KB
# into the module's interface (a source-fuzz mutant). 2000 of them get 20 s here (under a second now; about 40 s before) and must give a
# few errors, not four for each level. Nested interpolations that are closed still build and print their text.
set -euo pipefail

compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/build/interpolation-unclosed"
rm -rf "$out"
mkdir -p "$out"
fail() { echo "interpolation unclosed: $*" >&2; exit 1; }

unclosed=$out/unclosed.ab
{
    printf 'fun invoke(function'
    for ((i = 0; i < 2000; i++)); do printf '"${'; done
    head -c 400000 /dev/zero | tr '\0' x
    printf '"int =\n    0\n\nfun main: int = 0\n'
} > "$unclosed"
set +e
timeout -k 5 20 "$compiler" build "$unclosed" -o "$out/unclosed" > "$out/unclosed.txt" 2>&1
status=$?
set -e
[[ $status -ne 124 && $status -ne 137 ]] || fail "no answer in 20 s for 2000 unclosed nested interpolations"
[[ $status -eq 1 ]] || { tail -3 "$out/unclosed.txt" >&2; fail "exit $status for unclosed interpolations, expected 1"; }
errors=$(grep -c '^error\[' "$out/unclosed.txt" || true)
((errors >= 1 && errors <= 20)) || fail "$errors errors for unclosed nested interpolations, expected from 1 to 20 (one place, not one for each level)"

# Closed ones, 40 deep: each level adds its quotes and braces, and the innermost text is the whole value.
closed=$out/closed.ab
{
    printf 'import "abla/io"\n\nfun main: int {\n    val s = "'
    for ((i = 0; i < 40; i++)); do printf '${"'; done
    printf 'inner'
    for ((i = 0; i < 40; i++)); do printf '"}'; done
    printf '"\n    println(s)\n    0\n}\n'
} > "$closed"
"$compiler" build "$closed" -o "$out/closed" > "$out/closed.txt" 2>&1 || { tail -5 "$out/closed.txt" >&2; fail "closed nested interpolations did not build"; }
[[ $("$out/closed") == inner ]] || fail "closed nested interpolations printed '$("$out/closed")', not 'inner'"
echo "interpolation unclosed: 2000 unclosed nested interpolations give $errors errors in time; 40 closed ones build and print their text"

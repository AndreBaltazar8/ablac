#!/usr/bin/env bash
# W_REDUNDANT_CONVERSION, opt-in (--warn-redundant-conversions): `int(x)` of an `int`, `f64(x)` of an `f64`, and the widening of a narrower integer to
# `int` where an `int` is wanted anyway (an argument of a function with no overload, a constructor's, a declared local's initializer) are named;
# a conversion that changes the value, a nominal type's, one that chooses an overload, and one that gives an inferred local its type are not.
set -euo pipefail
compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/redundant-conversions"
mkdir -p "$output_directory"
fail() { echo "redundant-conversions: $1"; [[ -f ${2:-} ]] && cat "$2"; exit 1; }
log="$output_directory/warn.log"
"$compiler" build "$project_root/tests/cases/redundant-conversion/main.ab" -o "$output_directory/program" --no-cache --warn-redundant-conversions > "$log" 2>&1 ||
    fail "the case did not build" "$log"
count=$(grep -c 'warning\[W_REDUNDANT_CONVERSION\]' "$log" || true)
[[ $count == 6 ]] || fail "$count warnings, not 6" "$log"
for text in '`int(...)` of int converts nothing' '`f64(...)` of f64 converts nothing' '`u8(...)` of u8 converts nothing' '`int(...)` widens u8 to `int`'; do
    grep -qF -- "$text" "$log" || fail "no warning '$text'" "$log"
done
plain="$output_directory/plain.log"
"$compiler" build "$project_root/tests/cases/redundant-conversion/main.ab" -o "$output_directory/program" --no-cache > "$plain" 2>&1 || fail "the case did not build" "$plain"
! grep -q W_REDUNDANT_CONVERSION "$plain" || fail "a warning without --warn-redundant-conversions" "$plain"
set +e
"$output_directory/program"
status=$?
set -e
[[ $status -eq 49 ]] || fail "the program exited with $status, not 49"
echo "redundant-conversions: the conversions that do nothing are named, the others are not"

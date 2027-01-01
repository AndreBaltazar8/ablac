#!/usr/bin/env bash
# In a module imported `as` an alias, a block-local `val x` shadows the module's top-level `x`
# only to the end of its block: a later read of `x` in the same function names the module's
# (it was left unrewritten, E_SEMANTIC identifier:x, because the function bound `x` somewhere).
# It starts after its initializer: in `val x = x(1)` the call is the module's, as in a module imported without a name.
# An initializer goes on past a line break by the parser's rules (after an operator, `else`, an `if`'s condition, ...).
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cases="$project_root/tests/cases/alias-local-shadow"
output_directory="$project_root/build/alias-local-shadow"
mkdir -p "$output_directory"

"$compiler" build "$cases/main.ab" -o "$output_directory/main"
set +e
"$output_directory/main"
status=$?
set -e
[[ $status -eq 42 ]] || { echo "alias-local-shadow: case $status failed" >&2; exit 1; }
expected=$(printf '%s\n' "typed 2" "mutable 4" "nested 5" "continued 2" "inLambda 5" "branches 11" "template 6" "inner 8" "loop 15" \
    "loopBlock 17" "after 9" "goesOn 36" "lines 9741 true 2" "ends 5 true -7 4")
for name in initializers-plain initializers-alias; do
    "$compiler" build "$cases/$name.ab" -o "$output_directory/$name"
    actual=$("$output_directory/$name")
    [[ $actual == "$expected" ]] || { echo "alias-local-shadow: $name printed: $actual" >&2; exit 1; }
done
echo "alias-local-shadow: a block-local starts after its initializer and ends with its block, in an aliased module too"

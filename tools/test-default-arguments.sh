#!/usr/bin/env bash
# What a call leaves out runs at the call: the parameter's default is checked there as if it were written as the argument.
# One pair of programs for each kind of call and rule (tests/cases/default-arguments): `-omitted` leaves the argument out and must be
# refused with the detail in its first line, `-given` is the same program with a harmless argument and must be accepted.
# `same-name-*`: a method of another class, or a built-in one, with the name of a method that has such a default is not that method.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cases="$project_root/tests/cases/default-arguments"
fail() { echo "default arguments: $*" >&2; exit 1; }

checked=0
for source in "$cases"/*.ab; do
    name=$(basename "$source" .ab)
    expectation=$(sed -n '1s|^// ||p' "$source")
    if log=$("$compiler" check "$source" 2>&1); then
        [[ $expectation == ok ]] || fail "$name was accepted (expected $expectation)"
    else
        [[ $expectation == error:* ]] || fail "$name was refused: $log"
        [[ $log == *"${expectation#error: }"* ]] || fail "$name: expected ${expectation#error: }, got $log"
    fi
    checked=$((checked + 1))
done
[[ $checked -ge 102 ]] || fail "only $checked programs found"
echo "default arguments: $checked programs checked (refused with their reason, or accepted)"

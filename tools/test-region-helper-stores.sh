#!/usr/bin/env bash
# What a function that a region calls may put into a global, and what it may hand back, follows from everything it calls: a helper that stores one
# argument in another or something global in one, at any distance and declared before or after its callers; a method, an extension or an interface's
# method given a global; a method that returns a local made from one; an argument left to its default or given by name; a program's own
# `Map` or `Cell`. One program for each (tests/cases/region-helper-stores): its first line says whether it must be accepted, or the detail it must
# be refused with.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cases="$project_root/tests/cases/region-helper-stores"
fail() { echo "region helper stores: $*" >&2; exit 1; }

checked=0
for source in "$cases"/*.ab; do
    name=$(basename "$source" .ab)
    expectation=$(sed -n '1s|^// ||p' "$source")
    if log=$("$compiler" check "$source" 2>&1); then
        [[ $expectation == ok ]] || fail "$name was accepted (expected $expectation)"
    else
        [[ $expectation == error:* ]] || fail "$name was refused: $log"
        [[ $log == *"detail: ${expectation#error: }"* ]] || fail "$name: expected ${expectation#error: }, got $log"
    fi
    checked=$((checked + 1))
done
[[ $checked -ge 132 ]] || fail "only $checked programs found"
echo "region helper stores: $checked programs checked (refused with their reason, or accepted)"

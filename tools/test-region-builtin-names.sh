#!/usr/bin/env bash
# A class may have a method named as one of a built-in type's (`get`, `append`, `clear`, ...). A call of it is checked as one of any other name, also in a
# function that a region calls, and through a field, an element, a loop, an interface, a generic class or a receiver whose type is not
# known; and the built-in methods stay allowed in a program with such a class. The same holds for an extension named as another built-in type's
# method, and for a program's own `Map` or `filledArray`, which isn't the built-in one. One program for each (tests/cases/region-builtin-names): its first
# line says whether it must be accepted, or the detail it must be refused with.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cases="$project_root/tests/cases/region-builtin-names"
fail() { echo "region builtin names: $*" >&2; exit 1; }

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
[[ $checked -ge 72 ]] || fail "only $checked programs found"
echo "region builtin names: $checked programs checked (refused with their reason, or accepted)"

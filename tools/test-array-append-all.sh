#!/usr/bin/env bash
# array.appendAll (abla/array): the elements of another array appended in order, the other left as it was, the same at
# compile time as at run time; resource elements are refused at compile time, and so is appending an array to itself.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/array-append-all
mkdir -p "$out"
cases=tests/cases/array-append-all

"$compiler" build "$cases/main.ab" --fast --strict-imports --no-cache -o "$out/test"
"$out/test" > "$out/actual"
printf '4 1 4 4 1 2 bc t3\n4 1 4 4 1 2 bc t3\n' > "$out/expected"
cmp "$out/expected" "$out/actual"

refused() { # fixture text
    if "$compiler" build "$cases/$1.ab" --fast --strict-imports --no-cache -o "$out/$1" > "$out/$1.log" 2>&1; then
        echo "array.appendAll accepted $1" >&2
        exit 1
    fi
    grep -F "$2" "$out/$1.log" >/dev/null || { echo "array.appendAll $1: missing '$2'" >&2; cat "$out/$1.log" >&2; exit 1; }
}
refused resource 'error[E_CT_PANIC]: array.appendAll requires copyable elements'
refused self 'ownership.mutable-alias'

echo 'array.appendAll appends in order, leaves its argument, matches at compile time and refuses resources and itself'

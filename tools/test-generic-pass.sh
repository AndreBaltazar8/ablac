#!/usr/bin/env bash
# The generics pass is skipped when every generic is a standard-library function that nothing names (bootstrapGenericsAllUnreachable,
# src/generics.ab). Each fixture names one in a single way and must still run: it ends with 42.
set -euo pipefail
compiler=${1:-build/ablac}
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
if [[ $compiler != /* ]]; then compiler=$root/$compiler; fi
out=build/generic-pass-test
mkdir -p "$out"
for name in method default method-default body lambda explicit-type-arguments; do
    "$compiler" build "tests/cases/generic-pass/$name.ab" -o "$out/$name" --fast --no-cache
    status=0
    "$out/$name" > "$out/$name.log" 2>&1 || status=$?
    [[ $status == 42 ]] || { cat "$out/$name.log" >&2; echo "generic-pass $name: exit $status, not 42" >&2; exit 1; }
done
echo 'generic pass: a standard-library generic named by a member call, a default argument, a lambda or a body is still found'

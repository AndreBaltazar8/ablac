#!/usr/bin/env bash
# The evaluator reuses a context only for the same declarations array in the same module graph: tests/cases/eval-shared-context
# builds two lists of one size whose first and last declarations agree, and one array refilled in place, and checks the shared and
# the staged parser's contexts.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/eval-shared-context
rm -rf "$out"
mkdir -p "$out"
fail() { echo "eval shared context: $1" >&2; [ -n "${2:-}" ] && cat "$2" >&2; exit 1; }
"$compiler" build tests/cases/eval-shared-context/main.ab -o "$out/check" --fast > "$out/build.log" 2>&1 || fail "the check did not build" "$out/build.log"
status=0
"$out/check" > "$out/run.log" 2>&1 || status=$?
[[ $status == 0 ]] || fail "a context was shared where it must not be (exit $status)" "$out/run.log"
[[ $(grep -c '^ok: ' "$out/run.log") == 8 ]] || fail "not every check ran" "$out/run.log"
echo "eval shared context: a context is reused only for the same declarations array in the same module graph, shared and staged"

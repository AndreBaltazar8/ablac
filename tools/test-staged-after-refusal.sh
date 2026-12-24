#!/usr/bin/env bash
# A build the import graph has already refused runs none of the program's own compile-time code (STAGED-AFTER-REFUSAL): tests/cases/
# staged-refusal/main.ab imports a module that does not exist and has a subparser handler that would fail; only the import error is
# reported. control.ab is the same program without the import: its handler runs and fails, so the check cannot pass for want of a handler.
set -euo pipefail

compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$project_root/build/staged-after-refusal"
rm -rf -- "$out"
mkdir -p "$out"
fail() { echo "staged after refusal: $*" >&2; exit 1; }
cd "$project_root"

status=0
"$compiler" --emit-llvm tests/cases/staged-refusal/control.ab > "$out/control.ll" 2> "$out/control.err" || status=$?
(( status != 0 )) || fail "the control built"
# (Any error of the handler names it.)
grep -Fq 'subparser' "$out/control.err" && grep -Fq '`parseBoom`' "$out/control.err" || { cat "$out/control.err" >&2; fail "the control's handler did not run and fail"; }

for tier in interp jit; do
    status=0
    ABLA_COMPILE_EVAL=$tier "$compiler" --emit-llvm tests/cases/staged-refusal/main.ab > "$out/main-$tier.ll" 2> "$out/main-$tier.err" || status=$?
    (( status != 0 )) || fail "the refused build ($tier) built"
    grep -q 'error\[E_IMPORT_NOT_FOUND\]' "$out/main-$tier.err" || { cat "$out/main-$tier.err" >&2; fail "the import error is missing ($tier)"; }
    if grep -Fq '`parseBoom`' "$out/main-$tier.err"; then
        cat "$out/main-$tier.err" >&2
        fail "the program's subparser handler ran after the graph was refused ($tier)"
    fi
done
# A `#compiler.transform` is the program's own compile-time code too: transform-control.ab (no bad import) runs it, and it fails; transform.ab
# (the same, with the bad import) reports only the import.
status=0
"$compiler" --emit-llvm tests/cases/staged-refusal/transform-control.ab > "$out/transform-control.ll" 2> "$out/transform-control.err" || status=$?
(( status != 0 )) || fail "the transform control built"
grep -q 'error\[E_COMPILER_TRANSFORM_ANNOTATION\]' "$out/transform-control.err" || { cat "$out/transform-control.err" >&2; fail "the control's transform did not run and fail"; }
for tier in interp jit; do
    status=0
    ABLA_COMPILE_EVAL=$tier "$compiler" --emit-llvm tests/cases/staged-refusal/transform.ab > "$out/transform-$tier.ll" 2> "$out/transform-$tier.err" || status=$?
    (( status != 0 )) || fail "the refused transform build ($tier) built"
    grep -q 'error\[E_IMPORT_NOT_FOUND\]' "$out/transform-$tier.err" || { cat "$out/transform-$tier.err" >&2; fail "the import error is missing ($tier)"; }
    if grep -q 'E_COMPILER_TRANSFORM_ANNOTATION' "$out/transform-$tier.err"; then
        cat "$out/transform-$tier.err" >&2
        fail "the program's transform ran after the graph was refused ($tier)"
    fi
done
echo "staged after refusal: a refused graph runs no handler or transform of the program's own; the controls' run"

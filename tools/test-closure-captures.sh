#!/usr/bin/env bash
set -euo pipefail

project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
compiler=${1:-$project_root/build/ablac}
output_directory=$project_root/build/tests/closure-captures
source_file=$project_root/tests/cases/modules/closure-captures.ab
program=$output_directory/program

mkdir -p "$output_directory"
for mode in "" --fast; do
    "$compiler" build "$source_file" -o "$program" $mode
    set +e
    "$program"
    status=$?
    set -e
    if [[ $status -ne 42 ]]; then
        printf 'closure captures %s: exited %d, expected 42\n' \
            "${mode:-default}" "$status" >&2
        exit 1
    fi
done

printf '%s\n' 'closures capture locals in loops and branches; boxed f64 results stay f64'

# Always exercise the optimized dispatcher, including in the fast-build gate.
(
    unset ABLA_TEST_FAST_BUILDS
    src="$project_root/tests/cases/closure-captures/dispatch.ab"
    for mode in release fast; do
        out="$output_directory/dispatch-$mode"
        flags=(--no-cache)
        if [[ $mode == fast ]]; then flags+=(--fast); fi
        ABLA_DEBUG=0 ABLA_KEEP_LLVM_TEXT=1 "$compiler" build "$src" "${flags[@]}" -o "$out"
        for stress in 0 1; do
            result=$(ABLA_GC_STRESS=$stress ABLA_GC_POISON=$stress "$out") ||
                { echo "closure dispatch failed ($mode, stress $stress, case $?)" >&2; exit 1; }
            [[ $result == ok ]] || { echo "closure dispatch ($mode): $result" >&2; exit 1; }
        done
    done
    if [[ $(uname -s) == Linux && $(uname -m) == x86_64 ]]; then
        ir="$output_directory/dispatch-release.ll"
        [[ $(grep -c '^captures.borrow[0-9]*:' "$ir") == 2 ]] ||
            { echo "only the two read-only lambdas may borrow captures" >&2; exit 1; }
        for n in 1 2; do
            grep -Eq "^  %captures.exact[0-9]* = icmp eq i64 %capture.count, $n$" "$ir" ||
                { echo "missing guard for $n captures" >&2; exit 1; }
        done
        [[ $(grep -Ec ' = and i1 %captures.exact[0-9]*, %arguments.exact[0-9]*$' "$ir") == 2 &&
           $(grep -Ec 'br i1 %captures.valid[0-9]*, label %captures.borrow[0-9]*, label %captures.merge$' "$ir") == 2 ]] ||
            { echo "a count mismatch must use the original capture merge" >&2; exit 1; }
    fi
)

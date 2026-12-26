#!/usr/bin/env bash
# An instruction the LLVM backend cannot lower stops its function. The store
# after it used to crash the compiler by consuming the missing value.
set -euo pipefail

compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/backend-unsupported-stops"
rm -rf "$output_directory"
mkdir -p "$output_directory"
fixture="$project_root/tests/cases/backend-unsupported-stops/main.ab"
err="$output_directory/err"

# Keep exercising the generic unsupported path as well as the diagnosed one.
# Section alignment, like static capacity, needs a constant.
sed 's/nativeStaticAllocate(text.size + 1)/nativeInternalSectionBytes("x", "test_cell", ".data.test", text.size)/' \
    "$fixture" > "$output_directory/section.ab"
sed 's/nativeStaticAllocate(text.size + 1)/nativeStaticAllocate(2147483648)/' \
    "$fixture" > "$output_directory/large.ab"

refused() {
    local source=$1 code=$2 status=0
    shift 2
    "$compiler" build "$source" "$@" --no-cache -o "$output_directory/main" \
        > "$output_directory/out" 2> "$err" || status=$?
    if [[ $status != 1 ]] || ! grep -Fq "error[$code]:" "$err" ||
        ! grep -Fq "  --> $source:7:14" "$err"; then
        echo "expected $code at $source:7:14 ($*), got status $status" >&2
        cat "$err" >&2
        exit 1
    fi
}

for mode in "" "--fast"; do
    for source in "$fixture" "$output_directory/large.ab"; do
        refused "$source" E_STATIC_CAPACITY ${mode:+"$mode"}
        if [[ $(grep -c '^error\[' "$err") != 1 ]] ||
            ! grep -Fq 'help: Use a compile-time integer up to 2147483647 directly at the call, e.g. nativeStaticAllocate(4 * 8).' "$err" ||
            ! grep -Fq '1 IR, 1 total error(s)' "$err"; then
            cat "$err" >&2
            exit 1
        fi
    done
    refused "$output_directory/section.ab" E_LLVM_INSTRUCTION_UNSUPPORTED ${mode:+"$mode"}
    grep -Fq 'function `cString` cannot lower' "$err"
    grep -Fq 'target `nativeInternalSectionBytes`' "$err"
done
# An intrinsic of another target is one ordinary error at its call.
printf 'import "abla/unsafe/xtensa"\n\n@export("probe")\ntrusted fun probe: void {\n    nativeXtensaDelayCycles(8)\n}\n\nfun main: int = 0\n' \
    > "$output_directory/target.ab"
for mode in "" "--fast"; do
    status=0
    "$compiler" build "$output_directory/target.ab" ${mode:+"$mode"} --no-cache -o "$output_directory/main" \
        > "$output_directory/out" 2> "$err" || status=$?
    if [[ $status != 1 ]] || [[ $(grep -c '^error\[' "$err") != 1 ]] ||
        ! grep -Fq 'error[E_TARGET_INTRINSIC]: `nativeXtensaDelayCycles` needs an Xtensa target' "$err" ||
        ! grep -Fq "  --> $output_directory/target.ab:5:5" "$err"; then
        echo "expected one E_TARGET_INTRINSIC at 5:5 ($mode), got status $status" >&2
        cat "$err" >&2
        exit 1
    fi
done
echo "backend unsupported stops: ok"

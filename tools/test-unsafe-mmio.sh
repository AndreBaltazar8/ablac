#!/usr/bin/env bash
set -euo pipefail

compiler=${1:-build/ablac}
output=build/tests/unsafe-mmio.ll
mkdir -p "$(dirname "$output")"
"$compiler" --emit-llvm tests/cases/modules/unsafe-mmio.ab > "$output"

for instruction in \
    'load volatile i8' \
    'load volatile i16' \
    'load volatile i32' \
    'load volatile i64' \
    'store volatile i8' \
    'store volatile i16' \
    'store volatile i32' \
    'store volatile i64'
do
    if ! grep -Fq "$instruction" "$output"; then
        echo "missing LLVM MMIO instruction: $instruction" >&2
        exit 1
    fi
done

# A raw access promises LLVM no alignment where the target reads an unaligned word (a text's bytes start anywhere). Elsewhere
# it stays one access: at align 1 a device register would be read a byte at a time.
raw=tests/cases/unsafe-raw/alignment.ab
"$compiler" --emit-llvm "$raw" > "$output"
grep -qE 'load i32, ptr %unsafe[^,]*, align 1,' "$output" && grep -qE 'store i32 %unsafe[^,]*, ptr %unsafe[^,]*, align 1,' "$output" || {
    echo 'a raw load or store promises LLVM an alignment' >&2
    exit 1
}
. tools/xtensa-test-tools.sh
tools_directory=build/tests/unsafe-raw-xtensa-tools
abla_xtensa_test_prepare "$tools_directory"
[[ $compiler == /* ]] || compiler=$PWD/$compiler
abla_xtensa_test_build "$compiler" "$tools_directory" build "$raw" -o build/tests/unsafe-raw-xtensa.o --no-cache \
    --target-triple xtensa-esp-unknown-elf --object-format elf --emit object
assembly=$(llvm-objdump -d --mattr=+windowed,+density --disassemble-symbols=rawLoad,rawStore build/tests/unsafe-raw-xtensa.o)
grep -qw 'l32i\(\.n\)\?' <<<"$assembly" && grep -qw 's32i\(\.n\)\?' <<<"$assembly" && ! grep -qwE 'l8ui|s8i' <<<"$assembly" || {
    printf 'a raw 32-bit access is split on Xtensa:\n%s\n' "$assembly" >&2
    exit 1
}

echo "unsafe MMIO LLVM lowering passed"

#!/usr/bin/env bash
# abla/crypto/mlkem's kernels, on vectors and scalar, and its operations against the module as it was before them (tests/cases/mlkem-fast/old-mlkem.ab), release and
# --fast, and on AArch64 under qemu where there is one. NIST's vectors are in tools/test-crypto-pure.sh, Go's answers in tools/test-mlkem-go-differential.sh, and what is
# read of the code for constant time in tools/test-ct.sh.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=$root/build/mlkem-fast
rm -rf "$out"
mkdir -p "$out"
cp tests/cases/mlkem-fast/*.ab "$out/"
sed -n '/^\/\/ BEGIN MLKEM SECRET CORE$/,/^\/\/ END MLKEM SECRET CORE$/p' stdlib/abla/crypto/mlkem/entry.ab >> "$out/main.ab"
grep -q '^// END MLKEM SECRET CORE$' "$out/main.ab" || { echo "mlkem-fast: the module's secret core was not found" >&2; exit 1; }
run() { # label, rounds, build flags
    local label=$1 rounds=$2
    shift 2
    "$compiler" build "$out/main.ab" -o "$out/main.$label" --no-cache --stdlib-internals "$@"
    local result runner=("$root/tools/run-limited.sh")
    [[ $label == aarch64 ]] && runner=(qemu-aarch64)
    result=$("${runner[@]}" "$out/main.$label" "$rounds") || { echo "mlkem-fast ($label): $result" >&2; exit 1; }
    [[ $result == 'mlkem-fast ok' ]] || { echo "mlkem-fast ($label): $result" >&2; exit 1; }
    echo "ok   ML-KEM kernels and operations against the old ones, $label"
}
run release 2048
run fast 256 --fast
if command -v qemu-aarch64 > /dev/null; then run aarch64 256 --target aarch64-linux; else echo "skip aarch64: no qemu-aarch64"; fi

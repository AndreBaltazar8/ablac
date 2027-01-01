#!/usr/bin/env bash
# The constants P-256 and Ed25519 keep ready (prepared moduli, b, the generator's table) are what the general code makes of the numbers they come from:
# tests/cases/crypto-pure/curve-constants.ab. They are private to their files, so the test builds against a copy of the library that opens them.
# Usage: tools/test-curve-constants.sh [compiler]
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/curve-constants
rm -rf build/curve-constants
mkdir -p "$out"
cp -r stdlib "$out/stdlib-open"
sed -i -E 's/^private (val P256_|trusted fun p256CombTable|fun ed25519OrderBlock)/\1/' \
    "$out/stdlib-open/abla/crypto/p256/core.ab" "$out/stdlib-open/abla/crypto/ed25519/core.ab"
ABLA_STDLIB="$root/$out/stdlib-open" "$compiler" build tests/cases/crypto-pure/curve-constants.ab -o "$out/curve-constants" --stdlib-internals --no-cache
result=$("$root/tools/run-limited.sh" "$out/curve-constants") || { echo "curve constants: $result" >&2; exit 1; }
[[ $result == 'curve constants ok' ]] || { echo "curve constants: $result" >&2; exit 1; }
echo 'ok   the constants of P-256 and Ed25519 are what the general code makes'

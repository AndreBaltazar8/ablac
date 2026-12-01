#!/usr/bin/env bash
# httpDecimalLength (tests/cases/http-decimal-length): every digit is held to the maximum, also near the largest int, so a number too
# large for an int is refused rather than wrapped; Content-Length through httpRequestFraming with the largest limit.
#
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/build/http-decimal-length"
rm -rf "$out"
mkdir -p "$out"
source="$root/tests/cases/http-decimal-length/main.ab"
expected=$(sed -n '/^\/\/ output:$/,$p' "$source" | sed '1d; s|^// ||')
"$compiler" build "$source" -o "$out/program" --fast > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
result=$(timeout 60 "$out/program" 2>&1) || result="failed: $result"
[[ $result == "$expected" ]] || { echo "http-decimal-length: got" >&2; echo "$result" >&2; echo "expected" >&2; echo "$expected" >&2; exit 1; }
echo 'http decimal length: every digit held to the maximum, no wrapping'

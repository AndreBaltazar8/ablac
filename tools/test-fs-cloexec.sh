#!/usr/bin/env bash
# Path's reads, writes, appends and listings open their descriptors with O_CLOEXEC (tests/cases/fs-cloexec): processes started by another
# thread meanwhile get none of them. Linux only (it reads /proc).
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
if [[ $(uname -s) != Linux ]]; then echo 'fs cloexec: skipped (Linux only)'; exit 0; fi
out="$root/build/fs-cloexec"
rm -rf "$out"
mkdir -p "$out/work/files/many"
work="$out/work"
(cd "$work/files/many" && seq 20000 | xargs touch)

source="$root/tests/cases/fs-cloexec/main.ab"
expected=$(sed -n '/^\/\/ output:$/,$p' "$source" | sed '1d; s|^// ||')
"$compiler" build "$source" -o "$out/program" --fast > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
result=$(cd "$work" && timeout 300 "$out/program" 2>&1) || result="failed: $result"
[[ $result == "$expected" ]] || { echo "fs-cloexec: got" >&2; echo "$result" >&2; echo "expected" >&2; echo "$expected" >&2; exit 1; }
echo 'fs cloexec: no child got a file Path had open'

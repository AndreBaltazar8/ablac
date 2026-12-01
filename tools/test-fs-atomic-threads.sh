#!/usr/bin/env bash
# Path.writeTextAtomic from two threads at once (tests/cases/fs-atomic-threads): each write has its own temporary, so every write succeeds,
# the file is always one write's contents whole, and no temporary is left.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/build/fs-atomic-threads"
rm -rf "$out"
mkdir -p "$out/work"
work="$out/work"
head -c 300000 /dev/zero | tr '\0' a > "$work/same.txt"

source="$root/tests/cases/fs-atomic-threads/main.ab"
expected=$(sed -n '/^\/\/ output:$/,$p' "$source" | sed '1d; s|^// ||')
"$compiler" build "$source" -o "$out/program" --fast > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
result=$(cd "$work" && timeout 300 "$out/program" 2>&1) || result="failed: $result"
[[ $result == "$expected" ]] || { echo "fs-atomic-threads: got" >&2; echo "$result" >&2; echo "expected" >&2; echo "$expected" >&2; exit 1; }
echo 'fs atomic threads: two threads replacing one file, every write whole, no temporary left'

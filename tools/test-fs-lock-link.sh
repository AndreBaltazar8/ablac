#!/usr/bin/env bash
# Path.fileLock opens its file without following a link and creates it with mode 600 (tests/cases/fs-lock-link). Linux only (it reads the mode with GNU stat).
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
if [[ $(uname -s) != Linux ]]; then echo 'fs lock link: skipped (Linux only)'; exit 0; fi
out="$root/build/fs-lock-link"
rm -rf "$out"
mkdir -p "$out/work"
source="$root/tests/cases/fs-lock-link/main.ab"
expected=$(sed -n '/^\/\/ output:$/,$p' "$source" | sed '1d; s|^// ||')
"$compiler" build "$source" -o "$out/program" --fast > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
result=$(cd "$out/work" && umask 022 && timeout 60 "$out/program" 2>&1) || result="failed: $result"
[[ $result == "$expected" ]] || { echo "fs-lock-link: got" >&2; echo "$result" >&2; echo "expected" >&2; echo "$expected" >&2; exit 1; }
echo 'fs lock link: a lock path that is a link is refused; a new lock file is mode 600'

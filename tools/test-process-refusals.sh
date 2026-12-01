#!/usr/bin/env bash
# tests/cases/process-refusals: a NUL byte in an argument, environment value or path, or an environment name that is empty or holds `=`, refuses the command (-22), and a child poll() already
# collected is not signalled by stop() or stopTree() (checked under strace, where the host has it: no kill of its id or its group). Linux and macOS.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
case $(uname -s) in Linux|Darwin) ;; *) echo 'process refusals: skipped (Linux and macOS only)'; exit 0 ;; esac
out="$root/build/process-refusals"
rm -rf "$out"
mkdir -p "$out/work"
source="$root/tests/cases/process-refusals/main.ab"
expected=$(sed -n '/^\/\/ output:$/,$p' "$source" | sed '1d; s|^// ||')
"$compiler" build "$source" -o "$out/program" --fast > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
traced=""
if [[ $(uname -s) == Linux ]] && command -v strace > /dev/null && strace -o /dev/null true 2>/dev/null; then traced=yes; fi
if [[ -n $traced ]]; then
    result=$(cd "$out/work" && timeout 60 strace -f -e trace=kill -o "$out/kill.trace" "$out/program" 2>&1) || result="failed: $result"
else
    result=$(cd "$out/work" && timeout 60 "$out/program" 2>&1) || result="failed: $result"
fi
[[ $result == "$expected" ]] || { echo "process-refusals: got" >&2; echo "$result" >&2; echo "expected" >&2; echo "$expected" >&2; exit 1; }
if [[ -n $traced ]]; then
    read -r child group < "$out/work/reaped.txt"
    if grep -E "kill\((-?$child|-?$group)," "$out/kill.trace" > "$out/kills.txt"; then
        echo "process-refusals: a collected child was signalled:" >&2; cat "$out/kills.txt" >&2; exit 1
    fi
    echo 'process refusals: NUL bytes refused (-22); a collected child is not signalled (strace)'
else
    echo 'process refusals: NUL bytes refused (-22); the no-signal check skipped (no strace)'
fi

#!/usr/bin/env bash
# startSupervisedProcess with environment overrides (tests/cases/process-start-configured): the overrides go into the child's own
# environment on top of the inherited one, a program path holding "=" runs, a bare name is found through an overridden PATH, and a
# name holding "=" or empty is refused. Linux and macOS.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
case $(uname -s) in Linux|Darwin) ;; *) echo 'process start configured: skipped (Linux and macOS only)'; exit 0 ;; esac
out="$root/build/process-start-configured"
rm -rf "$out"
mkdir -p "$out/work/a=b" "$out/work/bin2"
work="$out/work"
printf '#!/bin/sh\necho $GREETING $INHERITED $WITH_EQUALS\n' > "$work/a=b/tool"; chmod 755 "$work/a=b/tool"
printf '#!/bin/sh\necho bin2\n' > "$work/bin2/only-in-bin2"; chmod 755 "$work/bin2/only-in-bin2"

source="$root/tests/cases/process-start-configured/main.ab"
expected=$(sed -n '/^\/\/ output:$/,$p' "$source" | sed '1d; s|^// ||')
"$compiler" build "$source" -o "$out/program" --fast > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
result=$(cd "$work" && INHERITED=yes timeout 60 "$out/program" 2>&1) || result="failed: $result"
[[ $result == "$expected" ]] || { echo "process-start-configured: got" >&2; echo "$result" >&2; echo "expected" >&2; echo "$expected" >&2; exit 1; }
echo 'process start configured: overrides in the child environment, a path with "=" runs, PATH override used, bad names refused'

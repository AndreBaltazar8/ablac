#!/usr/bin/env bash
set -euo pipefail
compiler=${1:-build/ablac}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
"$compiler" build --fast tests/cases/process-capture-within/main.ab -o "$out/check"
"$compiler" build tests/cases/windows/capture-within.ab -o "$out/both"
cd "$out"
mkfifo blocked
printf abc >source
timeout 30 ./check
test ! -e started
status=0
printf 'not inherited\n' | timeout 30 ./both || status=$?
if [[ $status != 42 ]]; then
    echo "bounded capture returned $status, expected 42" >&2
    exit 1
fi

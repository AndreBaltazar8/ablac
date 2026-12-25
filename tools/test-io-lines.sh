#!/usr/bin/env bash
set -euo pipefail
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
"${1:-build/ablac}" build tests/cases/io-lines/main.ab --fast -o "$out/check"
cd "$out"
mkfifo fifo
printf 'ok\r\n' | timeout 30 ./check
timeout 30 ./check bad < .

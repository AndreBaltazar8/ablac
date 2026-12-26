#!/usr/bin/env bash
set -euo pipefail
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cases=tests/cases/watched-input
cc -Wall -Wextra "$cases/driver.c" -o "$out/drive"
"${1:-build/ablac}" build "$cases/main.ab" --fast -o "$out/check"
for input in pipe tty; do
    for mode in idle partial buffered eof eintr limit closed; do
        echo "watched input: $input $mode"
        timeout 10 "$out/drive" "$out/check" "$input" "$mode"
    done
done

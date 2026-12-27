#!/usr/bin/env bash
set -euo pipefail
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compiler=${1:-build/ablac}
src=tests/cases/io-terminal
cc -Wall -Wextra "$src/pty.c" -o "$out/pty"
cat >"$out/plain" <<'PLAIN'
0 false -1
1 false -1
2 false -1
9 false -1
-1 false -1
4294967296 false -1
PLAIN
check() {
    for width in 0 18 300; do
        columns=$width
        if [[ $width == 0 ]]; then columns=-1; fi
        sed -e "1s/false -1/true $columns/" -e "3s/false -1/true $columns/" "$out/plain" >"$out/want"
        "$out/pty" "$width" "$@" 9<&- >"$out/result"
        diff -u "$out/want" "$out/result"
    done
    # A pipe whose writer's result doesn't count: the program reads nothing and may be gone before the line is written.
    "$@" 9<&- < <(printf 'line\n' 2>/dev/null) 2>/dev/null >"$out/result"
    diff -u "$out/plain" "$out/result"
    for input in "$out/plain" /dev/null; do
        "$@" 9<&- <"$input" 2>/dev/null >"$out/result"
        diff -u "$out/plain" "$out/result"
    done
}
"$compiler" build "$src/main.ab" --fast -o "$out/check"
check "$out/check"
if [[ $(uname -s) == Linux ]] && command -v qemu-aarch64 >/dev/null; then
    "$compiler" build "$src/main.ab" --target aarch64-linux --fast -o "$out/arm"
    check qemu-aarch64 "$out/arm"
fi
echo 'terminal: PTY widths 0, 18, 300, pipe, file, null device and invalid descriptors passed'

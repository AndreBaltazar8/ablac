#!/usr/bin/env bash
# The package commands remove their trees themselves, with no `rm` (Windows has none): tests/cases/package-remove-tree calls the removal on
# trees with planted links to a directory and a file outside, at the top and inside. The links go, what they lead to stays. Under Wine
# (skipped with a message without it or lld-link) the same program removes a tree with read-only files, as git leaves its objects; junctions
# and links need Windows itself (tools/windows/test-syscalls.ps1).
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/package-remove-tree
rm -rf "$out"
mkdir -p "$out/outside/deep"
fail() { echo "package-remove-tree: $1" >&2; exit 1; }
echo kept > "$out/outside/kept.txt"
echo kept > "$out/outside/deep/kept.txt"
outside=$PWD/$out/outside
whole() { [[ $(cat "$out/outside/kept.txt" "$out/outside/deep/kept.txt" 2>&1) == $'kept\nkept' ]] || fail "$1 removed what a link leads to"; }
plant() {
    mkdir -p "$1/source/inner"
    echo text > "$1/source/inner/file.txt"
    echo object > "$1/source/inner/object"
    chmod 444 "$1/source/inner/object"
}
"$compiler" build tests/cases/package-remove-tree/main.ab -o "$out/linux" --fast --no-cache > "$out/linux.log" 2>&1 || { cat "$out/linux.log" >&2; fail "the case did not build"; }
plant "$out/tree"
ln -s "$outside" "$out/tree/source/linked"
ln -s "$outside/kept.txt" "$out/tree/source/inner/linked.txt"
ln -s ../../../outside/deep "$out/tree/source/inner/relative"
ln -s nowhere "$out/tree/source/dangling"
ln -s "$outside" "$out/link"
# No program to run: the removal is the compiler's own. A path that is not there is gone already.
PATH=/nonexistent "$out/linux" "$out/tree" "$out/link" "$out/missing" > "$out/linux.out" || fail "the Linux run failed"
[[ $(cat "$out/linux.out") == $'gone\ngone\ngone' ]] || fail "Linux: $(cat "$out/linux.out")"
[[ ! -e $out/tree && ! -L $out/link ]] || fail "Linux: something is left"
whole Linux

command -v lld-link > /dev/null || { echo "package-remove-tree: links are not followed on Linux; Wine skipped (no lld-link)"; exit 0; }
"$compiler" build tests/cases/package-remove-tree/main.ab --target x86_64-windows -o "$out/windows.exe" --fast --no-cache > "$out/windows.log" 2>&1 ||
    { cat "$out/windows.log" >&2; fail "the case did not build for Windows"; }
plant "$out/tree"
status=0
tools/windows/wine-run.sh "$out/windows.exe" "$out/tree" "$out/missing" > "$out/windows.out" 2>&1 || status=$?
[[ $status != 125 ]] || { echo "package-remove-tree: links are not followed on Linux; Wine skipped (not installed)"; exit 0; }
[[ $status == 0 && $(tr -d '\r' < "$out/windows.out") == $'gone\ngone' ]] || fail "Windows ($status): $(cat "$out/windows.out")"
[[ ! -e $out/tree ]] || fail "Windows: something is left: $(find "$out/tree")"
echo "package-remove-tree: trees with planted links and read-only files are removed without rm, and what the links lead to stays"

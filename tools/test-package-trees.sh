#!/usr/bin/env bash
# The package commands' trees (tests/cases/package-trees).
#   - Removal needs no `rm` (Windows has none): of trees with planted links to a directory and a file outside, at the top and inside, the
#     links go and what they lead to stays.
#   - A copy keeps a link as a link and never copies what it leads to. On Windows it needs no `cp`, and refuses a tree with a link.
# Under Wine (skipped with a message without it or lld-link) the same program copies and removes a tree with read-only files, as git leaves
# its objects; junctions and links need Windows itself (tools/windows/test-syscalls.ps1).
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/package-trees
rm -rf "$out"
mkdir -p "$out/outside/deep"
fail() { echo "package-trees: $1" >&2; exit 1; }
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
"$compiler" build tests/cases/package-trees/main.ab -o "$out/linux" --fast --no-cache > "$out/linux.log" 2>&1 || { cat "$out/linux.log" >&2; fail "the case did not build"; }
plant "$out/tree"
ln -s "$outside" "$out/tree/source/linked"
ln -s "$outside/kept.txt" "$out/tree/source/inner/linked.txt"
ln -s ../../../outside/deep "$out/tree/source/inner/relative"
ln -s nowhere "$out/tree/source/dangling"
ln -s "$outside" "$out/link"
[[ $("$out/linux" copy "$out/tree" "$out/made/copy") == copied ]] || fail "Linux: the copy was refused"
diff <(cd "$out/tree" && find . -printf '%p %y %l\n' | sort) <(cd "$out/made/copy" && find . -printf '%p %y %l\n' | sort) > /dev/null ||
    fail "Linux: the copy is not the tree: $(find "$out/made/copy" -printf '%p %y %l\n')"
whole "the copy"
# No program to run: the removal is the compiler's own. A path that is not there is gone already.
PATH=/nonexistent "$out/linux" remove "$out/tree" "$out/link" "$out/missing" > "$out/linux.out" || fail "the Linux run failed"
[[ $(cat "$out/linux.out") == $'gone\ngone\ngone' ]] || fail "Linux: $(cat "$out/linux.out")"
[[ ! -e $out/tree && ! -L $out/link ]] || fail "Linux: something is left"
whole Linux

command -v lld-link > /dev/null || { echo "package-trees: links are kept in a copy and not followed on Linux; Wine skipped (no lld-link)"; exit 0; }
"$compiler" build tests/cases/package-trees/main.ab --target x86_64-windows -o "$out/windows.exe" --fast --no-cache > "$out/windows.log" 2>&1 ||
    { cat "$out/windows.log" >&2; fail "the case did not build for Windows"; }
plant "$out/tree"
status=0
tools/windows/wine-run.sh "$out/windows.exe" copy "$out/tree" "$out/windows-made/copy" > "$out/windows-copy.out" 2> "$out/windows.err" || status=$?
if [[ $status != 125 ]]; then
    [[ $status == 0 && $(tr -d '\r' < "$out/windows-copy.out") == copied ]] || fail "Windows: the copy ($status): $(cat "$out/windows-copy.out" "$out/windows.err")"
    diff -r "$out/tree" "$out/windows-made/copy" || fail "Windows: the copy is not the tree"
    [[ ! -w $out/windows-made/copy/source/inner/object && -w $out/windows-made/copy/source/inner/file.txt ]] || fail "Windows: the copy lost what is read-only"
    status=0
fi
tools/windows/wine-run.sh "$out/windows.exe" remove "$out/tree" "$out/missing" > "$out/windows.out" 2> "$out/windows.err" || status=$?
[[ $status != 125 ]] || { echo "package-trees: links are kept in a copy and not followed on Linux; Wine skipped (not installed)"; exit 0; }
[[ $status == 0 && $(tr -d '\r' < "$out/windows.out") == $'gone\ngone' ]] || fail "Windows ($status): $(cat "$out/windows.out" "$out/windows.err")"
[[ ! -e $out/tree ]] || fail "Windows: something is left: $(find "$out/tree")"
echo "package-trees: trees with planted links and read-only files are copied and removed, without cp or rm on Windows, and what the links lead to stays"

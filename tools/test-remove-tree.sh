#!/usr/bin/env bash
# Path.removeTree (tests/cases/remove-tree): links in the tree and a link given as the path are removed themselves, never what they name; a tree
# whose paths are longer than PATH_MAX is removed (every name is opened from its directory); a directory that cannot be changed stays and the
# answer is false.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/build/remove-tree"
chmod -R u+rwx "$out" 2>/dev/null || true
rm -rf "$out"
mkdir -p "$out/work"
work="$out/work"
fail() { echo "remove-tree: $*" >&2; exit 1; }

mkdir -p "$work/outside/dir" "$work/tree/sub/deeper"
printf 'keep' > "$work/outside/keep.txt"; printf 'inner' > "$work/outside/dir/inner.txt"
printf 'a' > "$work/tree/a.txt"; printf 'b' > "$work/tree/sub/deeper/b.txt"
ln -s ../../outside/dir "$work/tree/sub/todir"; ln -s ../outside/keep.txt "$work/tree/tofile"
ln -s outside/dir "$work/toplink"
# 250 directories of 20-letter names: about 5,250 bytes of path, past PATH_MAX (4096).
(cd "$work" && mkdir long && cd long && for _ in $(seq 250); do mkdir dddddddddddddddddddd && cd dddddddddddddddddddd; done && printf 'f' > f.txt)
mkdir -p "$work/locked/inner"; printf 'x' > "$work/locked/inner/x.txt"; chmod 500 "$work/locked/inner"
printf 's' > "$work/single.txt"

source="$root/tests/cases/remove-tree/main.ab"
expected=$(sed -n '/^\/\/ output:$/,$p' "$source" | sed '1d; s|^// ||')
# As root a directory without write permission is changed anyway.
if [[ $(id -u) == 0 ]]; then expected=${expected//'locked: false still there true'/'locked: true still there false'}; fi
"$compiler" build "$source" -o "$out/program" --fast > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
result=$(cd "$work" && timeout 120 "$out/program" 2>&1) || result="failed: $result"
chmod -R u+rwx "$work/locked" 2>/dev/null || true
[[ $result == "$expected" ]] || { echo "remove-tree: got" >&2; echo "$result" >&2; echo "expected" >&2; echo "$expected" >&2; exit 1; }

[[ $(cat "$work/outside/keep.txt") == keep && $(cat "$work/outside/dir/inner.txt") == inner ]] || fail "what a link named was removed"
echo 'remove tree: links removed themselves, never what they name; deeper than PATH_MAX removed; what cannot be removed stays and says so'

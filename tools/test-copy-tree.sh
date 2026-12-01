#!/usr/bin/env bash
# Path.copyTreeTo (tests/cases/copy-tree): links are copied as links by default and followed only when asked, a link planted in the destination is
# never written through, a destination that is the source, inside it, or holds it is refused, permission bits are kept (no setuid), and what cannot
# be copied (a pipe, an unreadable file, a tree 300 deep) fails the copy. Linux only: the other hosts copy links only with followLinks.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/build/copy-tree"
chmod -R u+rwx "$out" 2>/dev/null || true
rm -rf "$out"
mkdir -p "$out/work"
work="$out/work"
fail() { echo "copy-tree: $*" >&2; exit 1; }

mkdir -p "$work/outside" "$work/tree/sub" "$work/tree/closed" "$work/victim-dir" "$work/outer/inner" "$work/pipes" "$work/unreadable" "$work/loop/sub"
printf 'secret' > "$work/outside/secret.txt"
printf 'keep' > "$work/victim.txt"
printf 'a' > "$work/tree/a.txt"; printf 'b' > "$work/tree/sub/b.txt"; printf 'c' > "$work/tree/closed/c.txt"
printf 'p' > "$work/tree/private.txt"; printf 'r' > "$work/tree/run.sh"; printf 's' > "$work/tree/special.sh"
chmod 600 "$work/tree/private.txt"; chmod 755 "$work/tree/run.sh"; chmod 4755 "$work/tree/special.sh"; chmod 700 "$work/tree/closed"
ln -s ../outside/secret.txt "$work/tree/secret"
ln -s tree "$work/viatree"
printf 'x' > "$work/outer/inner/x.txt"
ln -s .. "$work/loop/sub/one"; ln -s .. "$work/loop/sub/two"
mkdir -p "$work/planted-file" "$work/planted-dir" && ln -s ../victim.txt "$work/planted-file/a.txt" && ln -s ../victim-dir "$work/planted-dir/sub"
ln -s victim-dir "$work/planted-root"
mkdir -p "$work/hl"; printf a > "$work/hl/a.txt"; ln "$work/hl/a.txt" "$work/hl/hard.txt"
mkdir -p "$work/planted-pipe" "$work/xonly/dest" && mkfifo "$work/planted-pipe/a.txt" && chmod 311 "$work/xonly"
mkfifo "$work/pipes/p"; printf 'z' > "$work/pipes/z.txt"
printf 'u' > "$work/unreadable/u.txt"; chmod 000 "$work/unreadable/u.txt"
deep="$work/deep"; mkdir -p "$deep"; path="$deep"
for _ in $(seq 300); do path="$path/d"; done
mkdir -p "$path"; printf 'f' > "$path/f.txt"

source="$root/tests/cases/copy-tree/main.ab"
expected=$(sed -n '/^\/\/ output:$/,$p' "$source" | sed '1d; s|^// ||')
# As root a mode 000 file opens: that line copies one file.
if [[ $(id -u) == 0 ]]; then expected=${expected//'unreadable: -1'/'unreadable: 1'}; fi
"$compiler" build "$source" -o "$out/program" --fast > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
result=$(cd "$work" && timeout 120 "$out/program" 2>&1) || result="failed: $result"
[[ $result == "$expected" ]] || { echo "copy-tree: got" >&2; echo "$result" >&2; echo "expected" >&2; echo "$expected" >&2; exit 1; }

# What the planted links lead to is as it was, and nothing outside was written.
[[ $(cat "$work/victim.txt") == keep ]] || fail "a link planted at a file was written through"
[[ -z $(ls -A "$work/victim-dir") ]] || fail "a link planted at a directory was written through"
[[ $(cat "$work/outside/secret.txt") == secret ]] || fail "the outside file changed"
[[ $(stat -c %a "$work/plain/special.sh") == 755 ]] || fail "setuid was copied: $(stat -c %a "$work/plain/special.sh")"
[[ -d $work/plain/closed && ! -L $work/plain/closed ]] || fail "plain/closed is not a directory"
[[ -L $work/plain/secret && ! -e $work/followed/secret/x && -f $work/followed/secret ]] || fail "links: default must keep the link, followLinks must copy the file"
chmod -R u+rwx "$work/xonly" "$work/unreadable" 2>/dev/null || true
echo 'copy tree: links as links, never through a planted link, no copy into itself or onto its source, modes kept, what cannot be copied fails'

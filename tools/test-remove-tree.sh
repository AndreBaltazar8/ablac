#!/usr/bin/env bash
# Path.removeTree (tests/cases/remove-tree): links in the tree and a link given as the path are removed themselves, never what they name; a tree
# whose paths are longer than PATH_MAX is removed (every name is opened from its directory); a directory that cannot be changed stays and the
# answer is false; a path ending in "." or ".." is refused. Where the host allows them: a mount point in the tree is left (unshare), and with
# fstatat failing ENOSYS the answer is false and nothing is removed (strace).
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
mkdir -p "$work/dotted/sub"; printf 's' > "$work/dotted/sub/s.txt"; ln -s outside/dir "$work/outlink"

source="$root/tests/cases/remove-tree/main.ab"
expected=$(sed -n '/^\/\/ output:$/,$p' "$source" | sed '1d; s|^// ||')
# As root a directory without write permission is changed anyway.
if [[ $(id -u) == 0 ]]; then expected=${expected//'locked: false still there true'/'locked: true still there false'}; fi
"$compiler" build "$source" -o "$out/program" --fast > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
result=$(cd "$work" && timeout 120 "$out/program" 2>&1) || result="failed: $result"
chmod -R u+rwx "$work/locked" 2>/dev/null || true
[[ $result == "$expected" ]] || { echo "remove-tree: got" >&2; echo "$result" >&2; echo "expected" >&2; echo "$expected" >&2; exit 1; }

[[ $(cat "$work/outside/keep.txt") == keep && $(cat "$work/outside/dir/inner.txt") == inner ]] || fail "what a link named was removed"
# A mount point in the tree (a bind mount in a user and mount namespace): left with what it holds.
extra=""
mkdir -p "$work/mounted/mnt" "$work/mount-source"; printf 'i' > "$work/mount-source/inner.txt"; printf 'b' > "$work/mounted/beside.txt"
if unshare -rm true 2>/dev/null; then
    mounted=$(cd "$work" && timeout 60 unshare -rm sh -c 'mount --bind mount-source mounted/mnt && "$1" mount' _ "$out/program" 2>&1) || mounted="failed: $mounted"
    [[ $mounted == 'mount: false kept true beside false' ]] || fail "mount point: $mounted"
    [[ -f $work/mount-source/inner.txt ]] || fail "a mount point's contents were removed"
    extra="$extra, mount point left"
else
    extra="$extra, mount point skipped (no user namespaces)"
fi
# No directory-relative calls (fstatat failing ENOSYS): refused, nothing removed.
mkdir -p "$work/victim/sub"; printf 'v' > "$work/victim/sub/v.txt"
if command -v strace > /dev/null && strace -o /dev/null true 2>/dev/null; then
    single=$(cd "$work" && timeout 60 strace -f -o /dev/null -e trace=newfstatat -e inject=newfstatat:error=ENOSYS "$out/program" single 2>&1) || single="failed: $single"
    [[ $single == 'single: false' ]] || fail "fstatat ENOSYS: $single"
    [[ -f $work/victim/sub/v.txt ]] || fail "fstatat ENOSYS: something was removed"
    extra="$extra, ENOSYS refused"
    # statx failing ENOSYS: the mount id comes from name_to_handle_at instead, and the tree is removed.
    single=$(cd "$work" && timeout 60 strace -f -o /dev/null -e trace=statx -e inject=statx:error=ENOSYS "$out/program" single 2>&1) || single="failed: $single"
    [[ $single == 'single: true' && ! -e $work/victim ]] || fail "statx ENOSYS: $single"
    # Neither statx nor name_to_handle_at: no mount id, so the directory is refused, nothing removed (Linux).
    mkdir -p "$work/victim/sub"; printf 'v' > "$work/victim/sub/v.txt"
    single=$(cd "$work" && timeout 60 strace -f -o /dev/null -e trace=statx,name_to_handle_at -e inject=statx,name_to_handle_at:error=ENOSYS "$out/program" single 2>&1) || single="failed: $single"
    [[ $single == 'single: false' && -f $work/victim/sub/v.txt ]] || fail "no mount id: $single"
    extra="$extra, statx fallback and no-mount-id refusal"
else
    extra="$extra, ENOSYS skipped (no strace)"
fi
echo 'remove tree: links removed themselves, never what they name; deeper than PATH_MAX removed; what cannot be removed stays and says so; . and .. refused'"$extra"

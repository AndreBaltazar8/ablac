#!/usr/bin/env bash
# A build skips hashing a prepared package copy whose fingerprint (src/package_fingerprint.ab) matches the one recorded when it
# last hashed to the locked digest, so the fingerprint must change with any edit of the copy. On Linux the status-change time
# does: a file rewritten in place, with its size kept and its modification time set back (touch -d), still gets a new
# fingerprint. On Windows the runtime's status-change time is the last write time, which a program can set back, so there the
# copy is not fingerprinted at all and every build hashes it. tests/cases/package-fingerprint prints the fingerprint of a
# directory; it runs natively and, cross-built for x86_64-windows, under Wine (skipped with a message without Wine or lld-link).
# The Windows runner checks the same on Windows itself (ci.yml, windows-run: package-fingerprint.exe).
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/package-fingerprint
rm -rf "$out"
mkdir -p "$out/copy/sub"
out=$(cd "$out" && pwd)
fail() { echo "package fingerprint: $1" >&2; exit 1; }
source=tests/cases/package-fingerprint/main.ab

# plant: the copy as it was hashed, every entry last changed long ago.
plant() {
    printf 'fun depValue(): int = 7\n' > "$out/copy/dep.ab"
    printf 'fun other(): int = 1\n' > "$out/copy/sub/other.ab"
    touch -d '2020-01-02 03:04:05' "$out/copy/dep.ab" "$out/copy/sub/other.ab" "$out/copy/sub" "$out/copy"
}
# edit: dep.ab rewritten in place with the same size, and its modification time set back.
edit() {
    printf 'fun depValue(): int = 9\n' > "$out/copy/dep.ab"
    touch -d '2020-01-02 03:04:05' "$out/copy/dep.ab" "$out/copy"
}

"$compiler" build "$source" -o "$out/native" --fast --no-cache > "$out/native.log" 2>&1 || { cat "$out/native.log" >&2; fail "the program did not build for Linux"; }
plant
sleep 3
before=$("$out/native" "$out/copy")
edit
after=$("$out/native" "$out/copy")
[[ $before != "<none>" ]] || fail "Linux: a copy last changed in 2020 has no fingerprint"
[[ $before != "$after" ]] || fail "Linux: an edit with the modification time set back kept the fingerprint"

for tool in lld-link; do
    command -v "$tool" > /dev/null || { echo "package fingerprint: Linux checked; the Windows run is skipped ($tool is not installed)"; exit 0; }
done
"$compiler" build "$source" --target x86_64-windows -o "$out/fingerprint.exe" --fast --no-cache > "$out/windows.log" 2>&1 ||
    { cat "$out/windows.log" >&2; fail "the program did not build for x86_64-windows"; }
# on_windows NAME: the Windows program's line for the copy in $out/NAME.line (exit 125 from wine-run.sh: no Wine, skip).
on_windows() {
    local status=0
    tools/windows/wine-run.sh "$out/fingerprint.exe" "$out/copy" > "$out/$1.out" 2> "$out/$1.err" || status=$?
    [[ $status != 125 ]] || { echo "package fingerprint: Linux checked; the Windows run is skipped (Wine is not installed)"; exit 0; }
    [[ $status == 0 ]] || { cat "$out/$1.err" >&2; fail "the Windows program exited $status"; }
    tr -d '\r' < "$out/$1.out" > "$out/$1.line"
}
plant
sleep 3
on_windows before
edit
on_windows after
before=$(< "$out/before.line")
after=$(< "$out/after.line")
[[ $before == "<none>" && $after == "<none>" ]] ||
    fail "Windows: the copy was fingerprinted ($([[ $before == "$after" ]] && echo 'and an edit with the time set back kept the fingerprint' || echo 'with a fingerprint that changed this time'))"
echo "package fingerprint: on Linux an edit with the modification time set back changes the fingerprint; on Windows a prepared copy is never fingerprinted, so every build hashes it"

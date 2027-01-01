#!/usr/bin/env bash
# The compiler's private temporary directories (src/private_directory.ab; tests/cases/private-directory): made new with mode 0700
# whatever the umask leaves open, past names already taken (a dangling link too), in TMPDIR, else /tmp; on Windows in TMPDIR, TEMP or
# TMP (under Wine, skipped with a message without Wine or lld-link). The compiler itself runs no `mktemp`.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/private-directory
rm -rf "$out"
mkdir -p "$out/base" "$out/links" "$out/windows-base"
fail() { echo "private-directory: $1" >&2; exit 1; }
"$compiler" build tests/cases/private-directory/main.ab -o "$out/linux" --fast --no-cache > "$out/linux.log" 2>&1 ||
    { cat "$out/linux.log" >&2; fail "the case did not build"; }

(umask 0; TMPDIR=/somewhere TMP=/other TEMP=/other "$out/linux" "$out/base") > "$out/linux.out" || fail "$(cat "$out/linux.out")"
grep -qx 'private directory: ok' "$out/linux.out" || fail "$(cat "$out/linux.out")"
grep -qx 'base /somewhere' "$out/linux.out" || fail "TMPDIR is not the base: $(grep base "$out/linux.out")"
open=$(find "$out/base" -maxdepth 1 -type d \( -name 'private-*' -o -name free \) ! -perm 700)
[[ -z $open ]] || fail "others can enter $open"
[[ $(find "$out/base" -maxdepth 1 -type d -name 'private-*' | wc -l) == 2 ]] || fail "two private directories expected: $(ls "$out/base")"
# A dangling link of a name that is tried: passed over, and nothing made where it points.
ln -s "$PWD/$out/victim" "$out/links/taken"
ln -s "$PWD/$out/victim" "$out/links/file"
env -u TMPDIR TMP=/other TEMP=/other "$out/linux" "$out/links" > "$out/links.out" || true
grep -qx 'base /tmp' "$out/links.out" || fail "without TMPDIR the base is not /tmp: $(grep base "$out/links.out")"
! grep -q 'a taken name was used' "$out/links.out" || fail "a link of the name was used"

# An analysis service starts, answers and leaves no directory behind without running mktemp: the one first on PATH says so and fails.
# (PATH keeps the rest: the compiler may be a script.)
mkdir -p "$out/service" "$out/bin"
printf '#!/bin/sh\necho used >> "%s"\nexit 1\n' "$PWD/$out/mktemp.used" > "$out/bin/mktemp"
chmod +x "$out/bin/mktemp"
printf '%s\n' '{"schema":1,"id":1,"method":"initialize","params":{"workspaceRoots":[],"clientName":"t","clientVersion":"1","analysisMode":"graph-v2"}}' \
    '{"schema":1,"id":2,"method":"shutdown","params":{}}' |
    PATH="$PWD/$out/bin:$PATH" TMPDIR="$PWD/$out/service" "$compiler" analyze --stdio > "$out/service.out" 2> "$out/service.err" ||
    fail "the analysis service without mktemp: $(cat "$out/service.err")"
grep -q '"protocolVersion":1' "$out/service.out" || fail "the analysis service did not answer: $(head -c 300 "$out/service.out")"
[[ ! -e $out/mktemp.used ]] || fail "the analysis service ran mktemp"
[[ -z $(ls -A "$out/service") ]] || fail "the analysis service left $(ls -A "$out/service")"

command -v lld-link > /dev/null || { echo "private-directory: Linux checked; Wine skipped (no lld-link)"; exit 0; }
"$compiler" build tests/cases/private-directory/main.ab --target x86_64-windows -o "$out/windows.exe" --fast --no-cache > "$out/windows.log" 2>&1 ||
    { cat "$out/windows.log" >&2; fail "the case did not build for Windows"; }
status=0
env -u TMPDIR TEMP='C:\first' TMP='C:\second' tools/windows/wine-run.sh "$out/windows.exe" "$out/windows-base" > "$out/windows.out" 2>&1 || status=$?
[[ $status != 125 ]] || { echo "private-directory: Linux checked; Wine skipped (not installed)"; exit 0; }
tr -d '\r' < "$out/windows.out" > "$out/windows.lf"
[[ $status == 0 ]] && grep -qx 'private directory: ok' "$out/windows.lf" || fail "Windows ($status): $(cat "$out/windows.lf")"
grep -qxi 'base C:.*' "$out/windows.lf" || fail "Windows takes no TEMP or TMP: $(grep base "$out/windows.lf")"
echo "private-directory: private, new and past taken names on Linux and under Wine; the analysis service needs no mktemp"

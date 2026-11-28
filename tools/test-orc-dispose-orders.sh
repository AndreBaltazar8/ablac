#!/bin/sh
# abla/llvm/orc's disposal orders under memcheck (tests/cases/orc-session/dispose-orders.ab): a generation removed after
# its session's close, a second close, a second remove, an add and a lookup on a closed session. Each does nothing and
# touches no freed memory: memcheck reports nothing and the program prints what it should and ends with 42. (Before the
# session released its generations' trackers at its close, a remove after it read the freed JIT: invalid reads.)
# x86-64 Linux only. Without valgrind it skips, except in the development shell (ABLAC_DEV_SHELL), where it fails.
set -eu
compiler=${1:-build/ablac}
case $compiler in /*) ;; */*) compiler="$PWD/$compiler" ;; esac
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
out=build/orc-dispose-orders
rm -rf "$out"
mkdir -p "$out"
fail() { echo "orc dispose orders: $1" >&2; exit 1; }
[ "$(uname -s)/$(uname -m)" = Linux/x86_64 ] || { echo 'orc dispose orders: x86-64 Linux only; skipped'; exit 0; }
if ! command -v valgrind > /dev/null; then
    [ -z "${ABLAC_DEV_SHELL:-}" ] || fail 'no valgrind in the development shell (shell.nix lists it)'
    echo 'orc dispose orders: no valgrind; skipped'
    exit 0
fi
"$compiler" build tests/cases/orc-session/dispose-orders.ab -o "$out/program" --fast -g --no-cache --valgrind \
    > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; fail 'the program did not build'; }
status=0
timeout 600 valgrind --error-exitcode=9 --suppressions=tools/valgrind.supp --log-file="$out/memcheck.log" \
    "$out/program" > "$out/output" 2>&1 || status=$?
[ "$status" = 42 ] ||
    fail "status $status under memcheck: $(grep -m4 -E 'Invalid|uninitialised|ERROR SUMMARY' "$out/memcheck.log")"
grep 'ERROR SUMMARY: 0 errors' "$out/memcheck.log" > /dev/null || fail 'no clean memcheck summary'
expected='add 0 0 remove 0 main 42
close 0 again 0
remove after close 0 again 0 0
closed: add 128 lookup 128
busy lookup 0 true close 0
removes after close 0'
[ "$(cat "$out/output")" = "$expected" ] || { echo 'orc dispose orders: printed:' >&2; cat "$out/output" >&2; exit 1; }
echo 'orc dispose orders: remove after close, double close and remove, closed adds and lookups: no use of freed memory'

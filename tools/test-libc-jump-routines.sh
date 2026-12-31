#!/usr/bin/env bash
# The jump pair an x86-64 Linux image defines itself, abla_setjmp and abla_longjmp:
# tests/cases/libc-jump-routines retries a transaction from three frames down, with
# callee-saved registers holding known values in each; each build must define both
# locally and import no C jump. tests/cases/c-jump-library links a C archive that uses
# the C library's pairs, which must stay the C library's: a program that defined
# _setjmp itself caught the archive's calls, and glibc's longjmp read another format.
set -euo pipefail
compiler=${1:-build/ablac}
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
if [[ $(uname -s) != Linux || $(uname -m) != x86_64 ]]; then
    echo 'libc jump routines: x86-64 Linux only (macOS: tools/test-darwin-routines.sh)'
    exit 0
fi
out=build/libc-jump-routines
rm -rf "$out"
mkdir -p "$out"
for mode in release fast; do
    flags=(--no-cache)
    [[ $mode == fast ]] && flags+=(--fast)
    "$compiler" build tests/cases/libc-jump-routines/main.ab -o "$out/$mode" "${flags[@]}"
    status=0
    actual=$("$out/$mode") || status=$?
    [[ $status == 42 && $actual == 'libc jump routines: 50 of 50 rounds agree' ]] || {
        printf 'libc jump routines (%s): status %s: %s\n' "$mode" "$status" "$actual" >&2; exit 1; }
    for routine in setjmp longjmp; do
        if nm -D --undefined-only "$out/$mode" 2>/dev/null | awk '{print $NF}' | sed 's/@.*//' | grep -xE "_?$routine" >/dev/null; then
            echo "libc jump routines ($mode): $routine is imported" >&2; exit 1
        fi
        nm "$out/$mode" | grep -E " t abla_$routine\$" >/dev/null || {
            echo "libc jump routines ($mode): abla_$routine is not a local definition" >&2; exit 1; }
    done
done
echo "$actual (release and --fast), none imported"

case_dir=tests/cases/c-jump-library
for fortify in 0 2; do
    clang -O2 -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=$fortify -fPIC -c "$case_dir/jumps.c" -o "$out/jumps.o"
    rm -f "$out/libabla_c_jumps.a"
    llvm-ar rcs "$out/libabla_c_jumps.a" "$out/jumps.o"
    for mode in release fast; do
        flags=(--no-cache)
        [[ $mode == fast ]] && flags+=(--fast)
        LIBRARY_PATH="$PWD/$out${LIBRARY_PATH:+:$LIBRARY_PATH}" \
            "$compiler" build --project "$case_dir" -o "$out/c-$mode" "${flags[@]}"
        LIBRARY_PATH="$PWD/$out${LIBRARY_PATH:+:$LIBRARY_PATH}" \
            "$compiler" build --project "$case_dir" --emit shared-library -o "$out/libjumps-$mode.so" "${flags[@]}"
        clang "$case_dir/host.c" "$out/libjumps-$mode.so" -Wl,-rpath,"$PWD/$out" -o "$out/host-$mode"
        for program in c-$mode host-$mode; do
            status=0
            "$out/$program" || status=$?
            [[ $status == 42 ]] || {
                echo "libc jump routines ($program, _FORTIFY_SOURCE=$fortify): status $status instead of 42" >&2; exit 1; }
        done
        if nm "$out/c-$mode" | grep -E ' [tT] _?(setjmp|longjmp)$' >&2; then
            echo "libc jump routines ($mode): the program defines a C library jump" >&2; exit 1
        fi
    done
done
echo 'libc jump routines: a C archive keeps the C library pairs, in a program and in a shared library'

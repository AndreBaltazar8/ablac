#!/usr/bin/env bash
# Lists the dynamic imports of small hosted programs (built release and --fast)
# and of the compiler itself, and fails on any import that
# tools/libc-imports-allowlist.txt does not hold (#806: Abla should not
# require libc). The list is today's set and may only shrink: remove a line
# when its import goes away. Each line is "<subject> <symbol>"; the subject is
# a program and mode such as hello.release, or "compiler"; a needed shared
# library is listed as needed:<soname>. The compiler's libLLVM C API calls
# (versioned LLVM_*) are left out; its libraries are not.
# A program without a C library imports nothing at all: it is a static
# executable (checked below). Linux only: a macOS program keeps libSystem.
set -euo pipefail
export LC_ALL=C
compiler=${1:-build/ablac}
# The list was taken with ABLA_DEBUG and ABLA_TEST_FAST_BUILDS unset (--fast
# builds carry debug information; release builds are release). The suite
# sets ABLA_DEBUG=0, under which a --fast build's FastISel also calls memset,
# and may set ABLA_TEST_FAST_BUILDS=1, which makes every build --fast. Build
# the same way whoever runs it.
unset ABLA_DEBUG ABLA_TEST_FAST_BUILDS
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
if [[ $(uname -s) != Linux ]]; then
    echo 'libc imports: Linux only (macOS keeps libSystem)'
    exit 0
fi
allow=tools/libc-imports-allowlist.txt
[[ -f $allow ]] || { echo "libc imports: missing $allow" >&2; exit 1; }
if ! sort -cu "$allow"; then
    echo "libc imports: $allow must be sorted and unique" >&2
    exit 1
fi
nm=$(command -v nm || command -v llvm-nm || true)
[[ -n $nm ]] || { echo 'libc imports: nm or llvm-nm is needed' >&2; exit 1; }
out=build/libc-imports
rm -rf "$out"
mkdir -p "$out"
imports() { # subject binary
    local subject=$1 binary=$2
    readelf -d "$binary" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/needed:\1/p' |
        sed "s/^/$subject /"
    "$nm" -D --undefined-only --with-symbol-versions "$binary" |
        awk -v subject="$subject" '{ symbol = $NF
            if (symbol ~ /@LLVM_/) next
            sub(/@.*/, "", symbol)
            if (symbol != "") print subject " " symbol }'
}
# The undefined symbols of a binary, but for the two weak ones a program with threads asks the C library for when it has one: without it they
# stay null and the runtime doesn't call them.
undefined() {
    { "$nm" --undefined-only "$1" 2>/dev/null || true; } | awk '!($1 == "w" && ($2 == "_pthread_cleanup_push" || $2 == "_pthread_cleanup_pop"))'
}
actual=$out/actual.txt
: >"$actual"
for program in tests/cases/libc-imports/*.ab; do
    name=$(basename "$program" .ab)
    for mode in release fast; do
        flags=(--no-cache)
        [[ $mode == fast ]] && flags+=(--fast)
        if ! "$compiler" build "$program" -o "$out/$name.$mode" "${flags[@]}" >"$out/$name.$mode.log" 2>&1; then
            echo "libc imports: $program ($mode) did not build:" >&2
            tail -n 20 "$out/$name.$mode.log" >&2
            exit 1
        fi
        imports "$name.$mode" "$out/$name.$mode" >>"$actual"
    done
done
# An x86-64 Linux program links no libc unless it brings a C library (#806): its
# release and --fast builds have no interpreter, no dynamic section and no undefined
# symbol. tools/libc-imports-static-pending.txt names the programs that still link
# libc, each for a reason the file gives; it only shrinks, and a program on it that
# no longer links libc must be taken off.
pending=tools/libc-imports-static-pending.txt
[[ -f $pending ]] || { echo "libc imports: missing $pending" >&2; exit 1; }
for program in tests/cases/libc-imports/*.ab; do
    name=$(basename "$program" .ab)
    for mode in release fast; do
        binary=$out/$name.$mode
        static=1
        if readelf -lW "$binary" | grep INTERP >/dev/null || readelf -dW "$binary" 2>/dev/null | grep NEEDED >/dev/null ||
            [[ -n $(undefined "$binary") ]]; then
            static=0
        fi
        if grep -qx "$name" "$pending"; then
            if [[ $static == 1 ]]; then
                echo "libc imports: $name.$mode links no libc now, remove $name from $pending" >&2
                exit 1
            fi
        elif [[ $static == 0 ]]; then
            echo "libc imports: $name.$mode links libc (it should not):" >&2
            "$compiler" build "$program" -o "$out/$name.verbose" --no-cache --verbose 2>&1 | grep '^note:' >&2 || true
            exit 1
        fi
    done
done
# A coverage build (--coverage-functions) is as libc-free as the program: the runtime's file, string and signal work is system calls and two
# internal helpers (src/backend/llvm/coverage.ab), not getenv, strstr, snprintf, open, write, rename; and it still writes its report.
for name in hello tasks; do
    for mode in release fast; do
        flags=(--no-cache --coverage-functions)
        [[ $mode == fast ]] && flags+=(--fast)
        binary=$out/$name.coverage.$mode
        if ! "$compiler" build "tests/cases/libc-imports/$name.ab" -o "$binary" "${flags[@]}" >"$binary.log" 2>&1; then
            echo "libc imports: $name with coverage ($mode) did not build:" >&2
            tail -n 20 "$binary.log" >&2
            exit 1
        fi
        if readelf -lW "$binary" | grep INTERP >/dev/null || readelf -dW "$binary" 2>/dev/null | grep NEEDED >/dev/null ||
            [[ -n $(undefined "$binary") ]]; then
            echo "libc imports: $name.coverage.$mode links libc (a coverage build should not):" >&2
            "$nm" --undefined-only "$binary" 2>&1 | head -10 >&2
            exit 1
        fi
        rm -f "$binary.report"
        ABLA_COVERAGE_OUT="$binary.report" "$binary" >/dev/null 2>&1 || true
        [[ -s $binary.report ]] || { echo "libc imports: $name.coverage.$mode wrote no coverage report" >&2; exit 1; }
    done
done
# A program that imports abla/http without a TLS connection links no OpenSSL.
if ! "$compiler" build tests/cases/libc-imports-http/main.ab -o "$out/http-plain" --no-cache >"$out/http-plain.log" 2>&1; then
    echo "libc imports: tests/cases/libc-imports-http did not build:" >&2
    tail -n 20 "$out/http-plain.log" >&2
    exit 1
fi
if readelf -d "$out/http-plain" | grep -E 'NEEDED.*(libssl|libcrypto)' >/dev/null; then
    echo "libc imports: a program that opens no TLS connection links OpenSSL" >&2
    exit 1
fi
# A libc-free executable is a static-pie that its start-up relocates: it has no interpreter and
# no libc, and the image lands somewhere else on every run (unless the kernel's address-space
# randomization is off).
if ! "$compiler" build tests/cases/libc-imports-aslr/main.ab -o "$out/aslr" --no-cache >"$out/aslr.log" 2>&1; then
    echo "libc imports: tests/cases/libc-imports-aslr did not build:" >&2
    tail -n 20 "$out/aslr.log" >&2
    exit 1
fi
if readelf -lW "$out/aslr" | grep INTERP >/dev/null || readelf -dW "$out/aslr" 2>/dev/null | grep NEEDED >/dev/null; then
    echo "libc imports: the address program links libc" >&2
    exit 1
fi
readelf -hW "$out/aslr" | grep 'Type: *DYN' >/dev/null ||
    { echo "libc imports: the libc-free executable is not position independent" >&2; exit 1; }
if [[ $(cat /proc/sys/kernel/randomize_va_space 2>/dev/null || echo 2) != 0 ]]; then
    addresses=$(for _ in 1 2 3 4 5 6 7 8; do "$out/aslr"; done | sort -u | wc -l)
    if [[ $addresses -lt 2 ]]; then
        echo "libc imports: eight runs of a libc-free executable printed one function address: no image randomization" >&2
        exit 1
    fi
fi
binary=$compiler
[[ -f $compiler.bin ]] && binary=$compiler.bin
if ! readelf -h "$binary" >/dev/null 2>&1; then
    echo "libc imports: $binary is not an ELF file (pass the compiler binary)" >&2
    exit 1
fi
imports compiler "$binary" >>"$actual"
sort -u -o "$actual" "$actual"
# Every subject must report its libraries: an empty listing would pass vacuously. (A static program, checked
# above, has none to report.)
for subject in $(for program in tests/cases/libc-imports/*.ab; do
    name=$(basename "$program" .ab); echo "$name.release $name.fast"; done) compiler; do
    # The statically linked compiler (#806 step C) is such a program too: no interpreter and nothing needed (nm still lists weak references of
    # libstdc++ and the thread-local access the static link resolves, so it does not decide there).
    file=$out/$subject
    [[ $subject != compiler ]] || file=$binary
    if ! readelf -lW "$file" | grep INTERP >/dev/null &&
        ! readelf -dW "$file" 2>/dev/null | grep NEEDED >/dev/null &&
        { [[ $subject == compiler ]] || [[ -z $(undefined "$file") ]]; }; then
        continue
    fi
    if ! grep -q "^$subject needed:" "$actual"; then
        echo "libc imports: no imports listed for $subject (is readelf working?)" >&2
        exit 1
    fi
done
unexpected=$(comm -23 "$actual" "$allow")
if [[ -n $unexpected ]]; then
    printf 'libc imports: new imports are not allowed (#806):\n%s\n' "$unexpected" >&2
    exit 1
fi
gone=$(comm -13 "$actual" "$allow")
if [[ -n $gone ]]; then
    printf 'libc imports: no longer imported, remove from %s:\n%s\n' "$allow" "$gone"
fi
# A shared library of the default x86-64 Linux target has its own memory and jump routines and makes its own
# system calls: it names no C library and leaves undefined only the dynamic loader's __tls_get_addr (its thread-locals),
# and a host process that loads it gets the right answer (the host's memcpy is not replaced).
if ! "$compiler" build tests/cases/libc-imports-library/main.ab --emit shared-library -o "$out/library.so" --no-cache >"$out/library.log" 2>&1; then
    echo "libc imports: tests/cases/libc-imports-library did not build:" >&2
    tail -n 20 "$out/library.log" >&2
    exit 1
fi
# Its #exportFunction runs as a compile-time slice in this process, which must not get the library's own memory and jump
# routines: ORC reported them as "JIT session error: Unexpected definitions ... memcpy, _longjmp, memmove, _setjmp".
if [[ -s "$out/library.log" ]]; then
    echo "libc imports: building the shared library printed:" >&2
    cat "$out/library.log" >&2
    exit 1
fi
if readelf -d "$out/library.so" | grep -E 'NEEDED.*(lib(c|pthread|ssl|crypto)\.so)' >/dev/null; then
    echo "libc imports: a shared library that brings no C library names one" >&2
    readelf -d "$out/library.so" | grep NEEDED >&2
    exit 1
fi
library_unexpected=$("$nm" -D --undefined-only "$out/library.so" | awk '{ s = $NF; sub(/@.*/, "", s); print s }' |
    grep -vx '__tls_get_addr' | grep -vx '_ITM_[a-zA-Z]*TMCloneTable\|__gmon_start__\|__cxa_finalize' || true)
if [[ -n $library_unexpected ]]; then
    printf 'libc imports: the shared library leaves undefined:\n%s\n' "$library_unexpected" >&2
    exit 1
fi
if command -v clang >/dev/null; then
    clang tests/cases/libc-imports-library/host.c -o "$out/library-host" -ldl
    [[ $("$out/library-host" "$PWD/$out/library.so") == 290 ]] || { echo 'libc imports: the shared library gave a wrong answer' >&2; exit 1; }
fi
printf 'libc imports: %d imports, all within the allowed list\n' "$(wc -l <"$actual")"

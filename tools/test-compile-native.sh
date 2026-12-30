#!/usr/bin/env bash
# Native code at compile time: extern:"c" calls (the compiler process's C
# library and a manifest native library built here), raw memory, the standard
# library's system calls, and the trusted.native grant that gates them.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
[[ $compiler == /* ]] || compiler="$project_root/$compiler"
cases="$project_root/tests/cases/compile-native"
output_directory="$project_root/build/compile-native"
rm -rf "$output_directory"
mkdir -p "$output_directory"

run_case() { # <case directory> <output> [compiler arguments…]
    local directory=$1 output=$2
    shift 2
    (cd "$directory" && "$compiler" "$@" main.ab -o "$output" --no-cache)
}

expect_42() { # <case directory> <program> [environment assignments…]
    local directory=$1 program=$2 status
    shift 2
    set +e
    (cd "$directory" && env "$@" "$program") > "$program.out"
    status=$?
    set -e
    if [[ $status -ne 42 ]]; then
        printf '%s exited %s, expected 42\n' "$program" "$status" >&2
        cat "$program.out" >&2
        exit 1
    fi
}

# The compiler process's C library, raw memory and abla/fs.
run_case "$cases/granted" "$output_directory/granted" build
expect_42 "$cases/granted" "$output_directory/granted"

# Denied: rejected by the effect analysis, and never performed.
printf 'keep\n' > "$cases/denied/sentinel.txt"
trap 'rm -f "$cases/denied/sentinel.txt"' EXIT
set +e
(cd "$cases/denied" && "$compiler" --emit-llvm main.ab) \
    > "$output_directory/denied.ll" 2> "$output_directory/denied.err"
denied=$?
set -e
[[ $denied -ne 0 ]] || exit 1
grep -q 'compile.effect-denied:trusted.native' "$output_directory/denied.err"

[[ -f $cases/denied/sentinel.txt ]] || {
    echo 'a denied compile-time C call was performed' >&2
    exit 1
}

# A parser handler (it runs before the effect analysis) is denied when evaluated.
printf 'keep\n' > "$cases/handler-denied/sentinel.txt"
trap 'rm -f "$cases/denied/sentinel.txt" "$cases/handler-denied/sentinel.txt"' EXIT
set +e
(cd "$cases/handler-denied" && "$compiler" --emit-llvm main.ab) \
    > "$output_directory/handler-denied.ll" 2> "$output_directory/handler-denied.err"
handler_denied=$?
set -e
[[ $handler_denied -ne 0 ]] || exit 1
grep -q 'E_COMPILE_NATIVE_DENIED' "$output_directory/handler-denied.err"
[[ -f $cases/handler-denied/sentinel.txt ]] || {
    echo 'a denied parser-handler C call was performed' >&2
    exit 1
}

# A manifest native library, built here and found through LIBRARY_PATH.
library_directory="$output_directory/lib"
mkdir -p "$library_directory"
if [[ $(uname -s) == Darwin ]]; then
    library="$library_directory/libctnative.dylib"
    clang -dynamiclib -O1 "$cases/library/ctnative.c" -o "$library" \
        -install_name "$library"
else
    library="$library_directory/libctnative.so"
    clang -shared -fPIC -O1 "$cases/library/ctnative.c" -o "$library"
fi
. "$project_root/tools/lib/static-compiler.sh"
if compiler_is_static "$compiler"; then
    # The statically linked compiler loads no shared object (decision #88): the library's symbols do not resolve, and the diagnostic says why.
    set +e
    (cd "$cases/library" && LIBRARY_PATH="$library_directory" "$compiler" build main.ab -o "$output_directory/library" --no-cache) \
        > "$output_directory/library-static.log" 2> "$output_directory/library-static.err"
    static_library=$?
    set -e
    [[ $static_library -ne 0 ]] || { echo 'a static compiler loaded a manifest native library' >&2; exit 1; }
    grep -q 'E_COMPILE_NATIVE_SYMBOL' "$output_directory/library-static.err"
    grep -q 'statically linked' "$output_directory/library-static.err" ||
        { cat "$output_directory/library-static.err" >&2; echo 'the missing-symbol diagnostic does not say the compiler is static' >&2; exit 1; }
else
LIBRARY_PATH="$library_directory" run_case "$cases/library" \
    "$output_directory/library" build
expect_42 "$cases/library" "$output_directory/library" \
    LD_LIBRARY_PATH="$library_directory" DYLD_LIBRARY_PATH="$library_directory"
# The same sites natively (the default tier leaves these loop-free ones to the interpreter): the
# generation resolves the library's symbols as the interpreter's calls do.
(cd "$cases/library" && LIBRARY_PATH="$library_directory" ABLA_COMPILE_EVAL=jit ABLA_COMPILE_EVAL_TRACE=1 \
    "$compiler" build main.ab -o "$output_directory/library-jit" --no-cache) \
    2> "$output_directory/library-jit.trace"
[[ $(grep -c '^note\[ct-jit\]: native at' "$output_directory/library-jit.trace") -eq 4 ]] ||
    { cat "$output_directory/library-jit.trace" >&2; echo "library: not every site ran natively under jit" >&2; exit 1; }
expect_42 "$cases/library" "$output_directory/library-jit" \
    LD_LIBRARY_PATH="$library_directory" DYLD_LIBRARY_PATH="$library_directory"
fi

# A library that is not found: the missing symbol names it.
set +e
(cd "$cases/library-missing" && "$compiler" build main.ab \
    -o "$output_directory/missing" --no-cache) \
    > "$output_directory/missing.log" 2> "$output_directory/missing.err"
missing=$?
set -e
[[ $missing -ne 0 ]] || exit 1
grep -q 'E_COMPILE_NATIVE_SYMBOL' "$output_directory/missing.err"
grep -q 'nativeLibraries not found: ctnativemissing' "$output_directory/missing.err"

# The flat host API: linked natively, performed at compile time under the
# capability each function implies.
rm -rf "$cases/host/build-host-compile" "$cases/host/build-host-run"
run_case "$cases/host" "$output_directory/host" build
expect_42 "$cases/host" "$output_directory/host"
rm -rf "$cases/host/build-host-compile" "$cases/host/build-host-run"
# Compile-time sockets are handles the compiler issued (#1320): a HostSocket written by hand, the first handle forged
# before any open, a closed one, another site's closed one and a wrong kind are all EBADF, and the compiler's own
# standard error, which the first site closes through a forged handle, still carries the note of each of the five
# network sites (a compiler before #1320 closed it: no note after the first site).
run_case "$cases/host-handles" "$output_directory/host-handles" build > "$output_directory/host-handles.build" 2>&1 || {
    cat "$output_directory/host-handles.build" >&2; exit 1
}
notes=$(grep -c 'note: non-reproducible' "$output_directory/host-handles.build" || true)
[[ $notes -ge 5 ]] || {
    cat "$output_directory/host-handles.build" >&2
    echo "compile-time code closed the compiler's standard error through a forged socket ($notes notes)" >&2; exit 1
}
expect_42 "$cases/host-handles" "$output_directory/host-handles"
rm -f "$cases/host-denied/denied-output.txt"
set +e
(cd "$cases/host-denied" && "$compiler" --emit-llvm main.ab) \
    > "$output_directory/host-denied.ll" 2> "$output_directory/host-denied.err"
host_denied=$?
set -e
[[ $host_denied -ne 0 ]] || exit 1
grep -q 'compile.effect-denied:filesystem.write:record->ablaHostWriteFileAtomic' \
    "$output_directory/host-denied.err"
[[ ! -e $cases/host-denied/denied-output.txt ]] || {
    echo 'a denied compile-time host write was performed' >&2
    exit 1
}

# abla/fs under a filesystem.read grant; println to the compiler's output.
# Keep this case cold: compilation creates build/ after its # reads. The
# directory-listing fixture must stay independent of that generated directory.
rm -rf "$cases/fs-read/build"
(cd "$cases/fs-read" && "$compiler" build main.ab -o "$output_directory/fs-read" --no-cache) \
    > "$output_directory/fs-read.compile.out"
grep -q 'compile time read 19 bytes' "$output_directory/fs-read.compile.out"
expect_42 "$cases/fs-read" "$output_directory/fs-read"
set +e
(cd "$cases/fs-read-denied" && "$compiler" build main.ab -o "$output_directory/fs-read-denied" --no-cache) \
    > "$output_directory/fs-read-denied.log" 2> "$output_directory/fs-read-denied.err"
fs_denied=$?
set -e
[[ $fs_denied -ne 0 ]] || exit 1
grep -q 'compile.effect-denied:filesystem.read' "$output_directory/fs-read-denied.err"
(cd "$cases/print-only" && "$compiler" build main.ab -o "$output_directory/print-only" --no-cache) \
    > "$output_directory/print-only.compile.out"
grep -q 'printed at compile time: 42' "$output_directory/print-only.compile.out"
expect_42 "$cases/print-only" "$output_directory/print-only"

# A second spelling must not turn a print into a native syscall or let
# readLine bypass process.io. Force the evaluator even on a JIT host.
(
    cd "$output_directory"
    export ABLA_COMPILE_EVAL=interp
    cat > print.ab <<'AB'
import "abla/io" as io
fun value: int {
    io.print("out")
    io.println("put")
    io.eprint("err")
    io.eprintln("or")
    42
}
fun main: int = #value()
AB
    "$compiler" build print.ab -o printed --no-cache >printed.out 2>printed.err
    printf 'output\n' | cmp - printed.out
    printf 'error\n' | cmp - printed.err
    for alias in plain qualified; do
        suffix='' prefix=''
        if [[ $alias == qualified ]]; then suffix=' as io' prefix='io.'; fi
        cat > read.ab <<AB
import "abla/io"$suffix
fun value: int = ${prefix}readLine().size
fun main: int = #value()
AB
        if "$compiler" --emit-llvm read.ab </dev/null >read.ll 2>read.err; then
            echo "compile-time $alias readLine ran without process.io" >&2
            exit 1
        fi
        grep -Fxq 'detail: compile.effect-denied:process.io:value->readLine' read.err
        ! grep -q 'trusted.native' read.err || exit 1
    done
)

# A failed read is journaled: the cached build is not reused once the file exists.
rm -rf "$cases/fs-cache/build" "$cases/fs-cache/late.txt"
(cd "$cases/fs-cache" && "$compiler" build main.ab -o "$output_directory/fs-cache" >/dev/null)
[[ $("$output_directory/fs-cache") == false ]] || exit 1
printf 'now here\n' > "$cases/fs-cache/late.txt"
(cd "$cases/fs-cache" && "$compiler" build main.ab -o "$output_directory/fs-cache" >/dev/null)
result=$("$output_directory/fs-cache")
rm -rf "$cases/fs-cache/build" "$cases/fs-cache/late.txt"
[[ $result == true ]] || {
    echo 'a cached build ignored a file that appeared after a failed compile-time read' >&2
    exit 1
}

# abla/fs writes under `#` are real writes, as at run time (#72): on disk at once, and kept when the build fails later.
rm -rf "$cases/fs-write/build-fs-write" "$cases/fs-write-failed/build-fs-write-failed"
run_case "$cases/fs-write" "$output_directory/fs-write" build > /dev/null
[[ $(cat "$cases/fs-write/build-fs-write/generated.txt") == $'first\nsecond' ]] || {
    echo 'a compile-time write did not reach the disk' >&2
    exit 1
}
expect_42 "$cases/fs-write" "$output_directory/fs-write"
rm -rf "$cases/fs-write/build-fs-write"
set +e
run_case "$cases/fs-write-failed" "$output_directory/fs-write-failed" build \
    > "$output_directory/fs-write-failed.log" 2>&1
write_failed=$?
set -e
[[ $write_failed -ne 0 ]] || exit 1
[[ $(cat "$cases/fs-write-failed/build-fs-write-failed/written.txt" 2>/dev/null) == written ]] || {
    echo 'a compile-time write was lost when the build failed later (writes are real writes)' >&2
    exit 1
}
rm -rf "$cases/fs-write-failed/build-fs-write-failed"

# Without the filesystem.write capability the write is denied and nothing is
# written.
rm -rf "$cases/fs-write-denied/build-fs-write-denied"
set +e
run_case "$cases/fs-write-denied" "$output_directory/fs-write-denied" build \
    > "$output_directory/fs-write-denied.log" 2>&1
write_denied=$?
set -e
[[ $write_denied -ne 0 ]] || exit 1
grep -q 'filesystem.write' "$output_directory/fs-write-denied.log" || {
    echo 'an ungranted compile-time write was not denied' >&2
    cat "$output_directory/fs-write-denied.log" >&2
    exit 1
}
[[ ! -e $cases/fs-write-denied/build-fs-write-denied ]] || {
    echo 'an ungranted compile-time write touched the tree' >&2
    exit 1
}

# The standard library's own raw memory is contained; a program's is not.
run_case "$cases/contained" "$output_directory/contained" build > /dev/null
expect_42 "$cases/contained" "$output_directory/contained"
set +e
run_case "$cases/uncontained" "$output_directory/uncontained" build \
    > "$output_directory/uncontained.log" 2>&1
uncontained=$?
set -e
[[ $uncontained -ne 0 ]] || exit 1
grep -q 'compile.effect-denied:trusted.native:poke->nativeByteBuffer' "$output_directory/uncontained.log"

# A program's static storage exists under `#`.
run_case "$cases/static-storage" "$output_directory/static-storage" build > /dev/null
expect_42 "$cases/static-storage" "$output_directory/static-storage"

# A word that needs a link-time address cannot use part of the compiler's
# address instead. Check all tiers, including the native tier's fallback.
for mode in interp jit auto; do
    status=0
    ABLA_COMPILE_EVAL=$mode run_case "$cases/static-address" "$output_directory/static-address" build \
        > "$output_directory/static-address-$mode.log" 2>&1 || status=$?
    if [[ $status != 1 ]] || ! grep -qF 'error[E_EVAL_NATIVE_ADDRESS]: Use integer constants in a compile-time table.' \
        "$output_directory/static-address-$mode.log"; then
        echo "static-address: expected a refusal under $mode, got status $status" >&2
        cat "$output_directory/static-address-$mode.log" >&2
        exit 1
    fi
done

# A null address (a store through it, a call to a symbol dlsym didn't find) is an
# evaluation error, never a crashed compiler.
set +e
run_case "$cases/null-address" "$output_directory/null-address" build \
    > "$output_directory/null-address.log" 2>&1
null_address=$?
set -e
if [[ $null_address -eq 0 || $null_address -ge 128 ]]; then
    echo "null-address: the compiler exited $null_address" >&2
    cat "$output_directory/null-address.log" >&2
    exit 1
fi
grep -q 'E_EVAL_NATIVE_ADDRESS.*ablaUnsafeStoreI64. at address 0' "$output_directory/null-address.log"
grep -q 'E_EVAL_NATIVE_ADDRESS.*ablaUnsafeCallVoid0. at address 0' "$output_directory/null-address.log"

echo "compile-time native: C calls, callbacks, raw memory, static storage, system calls, a manifest library, the host API, abla/fs reads and writes, println and contained standard-library memory; denied calls not performed, null addresses are errors"

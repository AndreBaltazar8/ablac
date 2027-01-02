#!/usr/bin/env bash
# abla/runtime/emutls (#826): the emulated thread-local storage the macOS compiler exports for `ablac run`, instead of
# compiler-rt's. tests/cases/emutls drives it through its interface with LLVM's control blocks (alignment, initial values,
# one copy per thread, forty rounds of nine threads racing on first use, the memory a thread leaves behind), release and
# --fast. Then a shared library that uses it from pthreads it did not start (x86-64 Linux and macOS: tests/cases/emutls/
# foreign-lib.ab and foreign-driver.c): hundreds of short-lived threads call one export, and no byte of the library's heap may
# stay behind (the pthread key's destructor frees what the runtime's thread-end hook cannot reach). Then, on any host: the object of a Mach-O (arm64-macos) program that exports it is made from the LLVM IR the
# compiler writes before it needs a macOS SDK, and `llvm-nm` must show ___emutls_get_address defined and no
# libSystem allocation or pthread-key symbol that the module adds (the compiler's own link on a Mac is judged by
# tools/test-libsystem-imports.sh in the macOS CI job).
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/emutls
rm -rf "$out"
mkdir -p "$out/mach"
for mode in release fast; do
    flags=(--no-cache)
    [[ $mode == fast ]] && flags+=(--fast)
    "$compiler" build tests/cases/emutls/main.ab -o "$out/main.$mode" "${flags[@]}"
    status=0
    result=$("$root/tools/run-limited.sh" "$out/main.$mode") || status=$?
    [[ $status -eq 42 ]] || { echo "emutls ($mode): exit $status: $result" >&2; exit 1; }
    [[ $result == *"emutls leak per thread: "* ]] || { echo "emutls ($mode): no leak line: $result" >&2; exit 1; }
    printf '%s\n' "$result" | grep 'emutls leak'
done
# A JIT-compiled program (`ablac run`): its runtime's own thread-locals (transaction descriptor, root-frame head) go through the
# compiler's ___emutls_get_address while five threads run transactions and force collections of the program's heap.
result=$("$compiler" run tests/cases/emutls/jit.ab 2>&1) || { echo "emutls (run): $result" >&2; exit 1; }
[[ $result == *"jit emutls ok"* ]] || { echo "emutls (run): $result" >&2; exit 1; }
# Many short threads of a JIT-compiled program: the compiler's thread-end function (stored in the program's runtime hook
# before main) frees their thread-locals, so the resident size stays put.
# Twice: the second run takes the program's object from the JIT cache (jit_cache.ab), which must find the hook as well.
for round in compiled cached; do
    result=$("$compiler" run tests/cases/emutls/jit-threads.ab 2>&1) || { echo "emutls (run, threads, $round): $result" >&2; exit 1; }
    [[ $result == *"jit emutls threads ok"* ]] || { echo "emutls (run, threads, $round): $result" >&2; exit 1; }
    printf '%s\n' "$result" | grep 'jit threads' || true
done
# A program that exports its own __emutls_get_address, as the compiler does (`ablac run src/orc_main.ab`): the JIT's
# thread-locals still take the host's. The program edits and reloads its own copy; twice from the same source, so the second
# run starts from the object cache. Two forms of the export: an alias of the function, and a function of its own (jit-own.ab).
own=$out/jit-own.ab
cp tests/cases/emutls/jit-own.ab "$out/jit-own-alias.ab"
sed 's|(control) // form-marker$|(control + lateZero) // form-marker|' tests/cases/emutls/jit-own.ab > "$out/jit-own-function.ab"
! cmp -s "$out/jit-own-alias.ab" "$out/jit-own-function.ab" || { echo "emutls: no form-marker in jit-own.ab" >&2; exit 1; }
for mode in "--live --o1" "--live --fast" "--no-live --o1" "--no-live --fast"; do
    expected="jit own emutls ok (reloaded)"
    [[ $mode != --no-live* ]] || expected="jit own emutls ok (no reload)"
    for round in alias-compiled alias-cached function-compiled function-cached; do
        cp "$out/jit-own-${round%-*}.ab" "$own"
        status=0
        # shellcheck disable=SC2086
        result=$("$compiler" run $mode "$own" -- "$own" 2>&1) || status=$?
        [[ $status -eq 42 && $result == *"$expected"* ]] ||
            { echo "emutls (run, own export, $mode, $round): exit $status: $result" >&2; exit 1; }
    done
done
# Threads the runtime did not start: waves of 8 short-lived pthreads of a C driver call an export that uses the emulated
# thread-locals; the library's live heap bytes after the waves and a sweep (abla_emutls_reclaim) must be those before them
# (0 left). On macOS a pthread key's destructor frees each thread's table as the thread ends (0 waiting before the sweep too);
# on Linux (system calls only, #806) a registry finds the threads that have gone with tgkill and frees their tables lazily:
# at most 64 KiB wait before the sweep (without it each thread leaves 2,248 bytes of this library's: 1,600 threads, 3.6 MB).
case "$(uname -s) $(uname -m)" in
    "Linux x86_64") foreign_flags=(-ldl -lpthread); foreign_allowed=65536 ;;
    Darwin*) foreign_flags=(); foreign_allowed=0 ;;
    *) foreign_flags=skip ;;
esac
if [[ ${foreign_flags[0]:-} == skip ]]; then
    echo "emutls: foreign threads: x86-64 Linux and macOS only"
else
    # Both libraries are built before either is run: a --fast library that does not link (a symbol a dylib lacks) must not wait
    # behind a release run's result (master CI, 2026-11-18: the fast dylib failed to link after the release one had passed).
    for mode in release fast; do
        flags=(--no-cache)
        [[ $mode == fast ]] && flags+=(--fast)
        library=foreign-$mode.so
        [[ $(uname -s) != Darwin ]] || library=foreign-$mode.dylib
        "$compiler" build tests/cases/emutls/foreign-lib.ab --emit shared-library -o "$out/$library" "${flags[@]}" \
            > "$out/foreign-$mode.build.log" 2>&1 || { cat "$out/foreign-$mode.build.log" >&2; echo "emutls: the foreign-thread library ($mode) did not build" >&2; exit 1; }
    done
    clang tests/cases/emutls/foreign-driver.c -o "$out/foreign-driver" ${foreign_flags[@]+"${foreign_flags[@]}"} ||
        { echo "emutls: the foreign-thread driver did not build" >&2; exit 1; }
    for mode in release fast; do
        library=foreign-$mode.so
        [[ $(uname -s) != Darwin ]] || library=foreign-$mode.dylib
        status=0
        # Each thread's stack counts in run-limited.sh's address space: sixteen of 128 MB, a limit often set for the compiler, pass its 2 GB.
        result=$(ulimit -Ss 8192; "$root/tools/run-limited.sh" "$out/foreign-driver" "$PWD/$out/$library" 200 8 "$foreign_allowed" 2>&1) || status=$?
        if [[ $status -ne 0 ]]; then
            echo "emutls (foreign threads, $mode): exit $status: $result" >&2
            # The driver's trap handler names the faulting address and the calls above it as offsets into their image: the
            # offsets into the library become the symbol before them (the library's symbol table, nm -n).
            while read -r offset; do
                best=
                while read -r address _ name; do
                    [[ -n $name && $address =~ ^[0-9a-fA-F]+$ ]] || continue
                    (( 16#$address <= offset )) || break
                    best=$name
                done < <(nm -n "$out/$library" 2> /dev/null)
                echo "emutls: $library+$offset is in ${best:-?}" >&2
            done < <(printf '%s\n' "$result" | sed -n "s/^emutls-trap: [a-z]* offset \(0x[0-9a-f]*\) in .*\/$library .*/\1/p")
            exit 1
        fi
        printf '%s\n' "$result"
        if [[ $(uname -s) == Linux && $mode == release ]]; then
            imports=$(nm -D --undefined-only "$out/$library")
            if [[ $imports == *pthread_key_create* || $imports == *pthread_setspecific* ]]; then
                echo "emutls: the Linux library imports a pthread key function (#806)" >&2
                exit 1
            fi
        fi
    done
fi
tools_dir=${ABLA_LLVM_TOOLS:-}
if [[ -z $tools_dir ]] || [[ ! -x $tools_dir/llc || ! -x $tools_dir/llvm-nm ]]; then
    tools_dir=$(dirname "$(command -v llc 2>/dev/null || true)")
fi
if [[ ! -x $tools_dir/llc || ! -x $tools_dir/llvm-nm ]]; then
    echo "emutls: no llc/llvm-nm (ABLA_LLVM_TOOLS): the Mach-O object check is skipped"
    echo "emutls ok"
    exit 0
fi
cat > "$out/mach/with.ab" <<'AB'
import "abla/runtime/emutls"
@export("__emutls_get_address")
trusted fun ablaEmutlsGetAddress(control: int): int = emutlsGetAddress(control)
fun main: int = 0
AB
cat > "$out/mach/without.ab" <<'AB'
fun main: int = 0
AB
sdk="$out/mach/no-sdk"
mkdir -p "$sdk"
for name in with without; do
    # The link needs an SDK; the IR is written before that, so the build is expected to fail after writing it.
    ABLA_MACOS_SDK="$PWD/$sdk" "$compiler" build "$out/mach/$name.ab" --target arm64-macos --no-cache -o "$out/mach/$name" \
        > "$out/mach/$name.log" 2>&1 || true
    [[ -s $out/mach/$name.ll ]] || { echo "emutls: no LLVM IR for $name: $(head -3 "$out/mach/$name.log")" >&2; exit 1; }
    "$tools_dir/llc" -mtriple=arm64-apple-macosx11.0.0 -O1 -filetype=obj "$out/mach/$name.ll" -o "$out/mach/$name.o"
    "$tools_dir/llvm-nm" -u "$out/mach/$name.o" | sort > "$out/mach/$name.undefined"
done
"$tools_dir/llvm-nm" "$out/mach/with.o" > "$out/mach/with.defined"
grep -q ' T ___emutls_get_address$' "$out/mach/with.defined" ||
    { echo "emutls: ___emutls_get_address is not defined by the Mach-O object" >&2; exit 1; }
added=$(comm -13 "$out/mach/without.undefined" "$out/mach/with.undefined" | grep -v '^$' || true)
# The export adapter brings __longjmp (the compiler already imports it); the key that frees the table of a thread the
# runtime did not start brings _pthread_key_create and _pthread_setspecific (nothing else of libSystem's); nothing else may be new.
bad=$(printf '%s\n' "$added" | grep -v -x -e '__longjmp' -e '_pthread_key_create' -e '_pthread_setspecific' | grep -v '^$' || true)
[[ -z $bad ]] || { echo "emutls: the module adds imports: $bad" >&2; exit 1; }
for symbol in _malloc _free _realloc _pthread_getspecific; do
    ! grep -qx "$symbol" "$out/mach/with.undefined" || { echo "emutls: the Mach-O object imports $symbol" >&2; exit 1; }
done
echo "emutls ok"

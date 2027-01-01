#!/usr/bin/env bash
# The compiler's own code jumps with the runtime's pair (abla_setjmp, abla_longjmp), and the code it links into its process, compile-time
# code and `ablac run`, with the C library's (_setjmp, _longjmp): the buffer formats differ, so none may be set by one pair and left by the
# other. tests/cases/ct-jump-border catches jumps in compile-time code (a retry, C's pairs, a checked export of a loaded Abla library) and is
# stopped by panics, a stack overflow and the time limit, each with 1 and 8 jobs. On x86-64 a preloaded library (watch.c) then checks that
# every _longjmp goes to a buffer _setjmp set, and a _longjmp of the other format must break a stop, or this test would notice nothing.
# The prebuilt runtime a package embeds for `ablac run` must use the C names too.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler=$PWD/$compiler
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
[[ $(uname -s) == Linux ]] || { echo 'ct jump border: Linux only'; exit 0; }
fail() { echo "ct jump border: $1" >&2; [[ -z ${2:-} ]] || tail -12 "$2" >&2; exit 1; }
out=$root/build/ct-jump-border
case_dir=tests/cases/ct-jump-border
. "$root/tools/lib/static-compiler.sh"
static=0
if compiler_is_static "$compiler"; then static=1; fi
rm -rf "$out"
mkdir -p "$out"
export ABLA_COMPILE_EVAL=jit
"$compiler" build $case_dir/library/main.ab --emit shared-library -o "$out/libborder_abla.so" --no-cache > "$out/library.log" 2>&1 ||
    fail 'the library does not build' "$out/library.log"
clang -O2 -shared -fPIC $case_dir/border.c tests/cases/c-jump-library/jumps.c "$out/libborder_abla.so" -Wl,-rpath,"$out" \
    -o "$out/libabla_ct_border.so"
export LIBRARY_PATH=$out${LIBRARY_PATH:+:$LIBRARY_PATH} LD_LIBRARY_PATH=$out${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}

# stops NAME CASE CODE JOBS [env assignments for the compiler...]: the site runs natively, stops there and is reported once.
stops() {
    local name=$1-$2 case=$2 code=$3 jobs=$4 limit=60 status=0
    shift 4
    if [[ $name == mixed-* ]]; then limit=5; fi
    env "$@" ABLA_NATIVE_JOBS="$jobs" ABLA_COMPILE_EVAL_TRACE=1 ABLA_COMPILE_EVAL_TIME_LIMIT=2 timeout -s KILL "$limit" "$compiler" build \
        "$case_dir/$case.ab" -o "$out/$name" --fast --no-cache > "$out/$name.log" 2>&1 || status=$?
    [[ $status == 1 && $(grep -c '^error\[' "$out/$name.log") == 1 ]] && grep -Fq "error[$code]" "$out/$name.log" ||
        fail "$name: exits $status" "$out/$name.log"
    grep -q 'note\[ct-jit\]: generation 1: ' "$out/$name.log" && ! grep -q 'note\[ct-jit\]: interpreted at' "$out/$name.log" ||
        fail "$name: the site did not run natively" "$out/$name.log"
}

# check NAME JOBS [env assignments for the compiler...]
check() {
    local name=$1 jobs=$2 status=0
    shift 2
    env "$@" ABLA_NATIVE_JOBS="$jobs" ABLA_COMPILE_EVAL_TRACE=1 "$compiler" build $case_dir/caught.ab -o "$out/$name-caught" --fast --no-cache \
        > "$out/$name-caught.log" 2>&1 || status=$?
    if [[ $static == 1 ]]; then
        # A statically linked compiler loads no shared object, so caught.ab's library is not there, and it says why.
        [[ $status == 1 ]] && grep -F 'E_COMPILE_NATIVE_SYMBOL' "$out/$name-caught.log" >/dev/null &&
            grep -F 'statically linked' "$out/$name-caught.log" >/dev/null ||
            fail "$name: caught.ab exits $status with a static compiler" "$out/$name-caught.log"
    else
        [[ $status == 0 ]] || fail "$name: caught.ab does not build" "$out/$name-caught.log"
        [[ $(grep -c 'note\[ct-jit\]: native at .*caught.ab' "$out/$name-caught.log") == 4 ]] ||
            fail "$name: a site of caught.ab did not run natively" "$out/$name-caught.log"
        "$out/$name-caught" > "$out/$name-caught.txt" || status=$?
        [[ $status == 42 && $(cat "$out/$name-caught.txt") == '330 7 41 true' ]] ||
            fail "$name: caught.ab exits $status" "$out/$name-caught.txt"
    fi
    stops "$name" panic E_EVAL_OUT_OF_BOUNDS "$jobs" "$@"
    stops "$name" transaction E_EVAL_OUT_OF_BOUNDS "$jobs" "$@"
    stops "$name" overflow E_EVAL_STACK_DEPTH "$jobs" "$@"
    stops "$name" spins E_CT_TIME_LIMIT "$jobs" "$@"
}

# both NAME [env assignments...]: the checks with 1 and with 8 jobs, side by side.
both() {
    local name=$1 one eight
    shift
    check "$name-1" 1 "$@" & one=$!
    check "$name-8" 8 "$@" & eight=$!
    wait $one || { wait $eight || :; exit 1; }
    wait $eight || exit 1
}
both plain

# The program itself in this process: its transactions, and a reload whose new initializer panics.
runs() {
    local name=$1 status=0
    shift
    env "$@" "$compiler" run --fast tests/cases/libc-jump-routines/main.ab > "$out/$name-run.log" 2>&1 || status=$?
    [[ $status == 42 ]] || fail "$name: ablac run exits $status" "$out/$name-run.log"
    cp tests/cases/live-jit/reload.ab "$out/reload.ab"
    status=0
    env "$@" "$compiler" run --live --fast "$out/reload.ab" -- "$out/reload.ab" > "$out/$name-reload.log" 2>&1 || status=$?
    [[ $status == 42 ]] && ! grep -q ': FAIL' "$out/$name-reload.log" || fail "$name: the live run exits $status" "$out/$name-reload.log"
}
runs plain

# What the packaged compiler embeds for `ablac run` is linked in its process: no pair of an image's own is there to call.
if [[ $(uname -m) == x86_64 ]]; then
    # (A root of its own: a toolchain that ships its fast runtime, as `make ablac` seeds one, would not build it here.)
    mkdir "$out/root"
    ln -s "$root/stdlib" "$out/root/stdlib"
    ln -s "$root/runtime" "$out/root/runtime"
    env -u ABLA_SEED_FAST_RUNTIME ABLA_SYSROOT="$out/root" ABLA_STDLIB="$root/stdlib" \
        ABLA_CACHE_DIR=$out/cache ABLA_ORC_RUNTIME_BITCODE=$out/runtime.bc ABLA_FAST_RUNTIME_OBJECT=1 "$compiler" build --fast --offline --no-cache \
        tests/cases/tour/01-hello.ab -o "$out/hello" > "$out/runtime.log" 2>&1 || fail 'the runtime bitcode does not build' "$out/runtime.log"
    [[ -s $out/runtime.bc ]] || fail 'no runtime bitcode was written' "$out/runtime.log"
    llvm-nm "$out/runtime.bc" > "$out/runtime.nm"
    grep -E ' U _longjmp$' "$out/runtime.nm" >/dev/null && ! grep -E ' abla_(set|long)jmp$' "$out/runtime.nm" >/dev/null ||
        fail 'the embedded runtime does not jump by the C name' <(grep jmp "$out/runtime.nm")
fi

# A preloaded library reaches only a compiler that takes the C library from the system.
if [[ $(uname -m) == x86_64 ]] && LC_ALL=C ldd "${ABLA_BORDER_BINARY:-$compiler}" 2>/dev/null | grep 'libLLVM' >/dev/null; then
    clang -O2 -shared -fPIC $case_dir/watch.c -o "$out/libwatch.so"
    clang -O2 -shared -fPIC -DMIXED $case_dir/watch.c -o "$out/libmixed.so"
    both watched LD_PRELOAD="$out/libwatch.so" ABLA_BORDER_LOG="$out/jumps"
    runs watched LD_PRELOAD="$out/libwatch.so" ABLA_BORDER_LOG="$out/jumps"
    [[ $(stat -c %s "$out/jumps") -ge 40 ]] || fail 'the watched jumps were not seen'
    # (The jump faults, and the fault handler's own jump faults again: the compiler never gets out.)
    (stops mixed panic E_EVAL_OUT_OF_BOUNDS 1 LD_PRELOAD="$out/libmixed.so") 2> "$out/mixed.txt" &&
        fail 'a _longjmp of another format changed nothing' "$out/mixed-panic.log"
    grep -q 'mixed-panic: exits' "$out/mixed.txt" || fail 'the mismatched run failed for another reason' "$out/mixed.txt"
    echo "ct jump border: $(stat -c %s "$out/jumps") jumps in the compiler's process, each to a buffer the same pair set"
fi
if [[ $static == 1 ]]; then
    echo 'ct jump border: panics, a stack overflow and the time limit in compile-time code, with 1 and 8 jobs (static compiler: no library)'
else
    echo 'ct jump border: retries, C pairs, caught panics, panics, a stack overflow and the time limit in compile-time code, with 1 and 8 jobs'
fi

#!/usr/bin/env bash
# Integer division, bounds checks, stack overflow and string ordering, at run
# time and under `#`: a zero divisor, an index out of bounds and (at run time) a
# stack overflow panic with their reason (exit 101); the first two are
# positioned errors at compile time; MIN / -1 wraps at every width, also in
# WebAssembly; a constant zero divisor and an ordering of something other than
# numbers and strings are errors.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cases="$project_root/tests/cases/runtime-checks"
out="$project_root/build/runtime-checks"
mkdir -p "$out"

fail() { echo "runtime checks: $*" >&2; exit 1; }

# The same text at run time and under `#`, and the expected text.
"$compiler" build "$cases/arithmetic.ab" -o "$out/arithmetic"
"$out/arithmetic" > "$out/arithmetic.out"
[[ $(sed -n 1p "$out/arithmetic.out") == "$(sed -n 2p "$out/arithmetic.out")" ]] ||
    fail "division differs under #"
grep -q -- ' -9223372036854775808:0 -9223372036854775808:0 16938 -9223372036854775808 0$' \
    "$out/arithmetic.out" || fail "MIN / -1 does not wrap"

"$compiler" build "$cases/string-order.ab" -o "$out/string-order"
"$out/string-order" > "$out/string-order.out"
[[ $(sed -n 1p "$out/string-order.out") == "$(sed -n 2p "$out/string-order.out")" ]] ||
    fail "string order differs under #"
expected_order=' <<= >>= <=>= <<= <<= >>= >>= <<= >>= <<= [][Zebra][apple][apples][fig][pear][été]'
[[ $(sed -n 1p "$out/string-order.out") == "$expected_order" ]] ||
    fail "string order: $(sed -n 1p "$out/string-order.out")"

"$compiler" build "$cases/widths.ab" -o "$out/widths"
"$out/widths" > "$out/widths.out"
expected_widths='-128 0 -32768 0 -2147483648 0 6148914691236517205 0 1 35 5 3 2'
printf '%s\n' "$expected_widths" "$expected_widths" | cmp -s - "$out/widths.out" ||
    fail "widths: $(cat "$out/widths.out")"
for which in int rem u8 i32 u64; do
    set +e
    "$out/widths" "$which" > /dev/null 2> "$out/widths-$which.err"
    status=$?
    set -e
    [[ $status -eq 101 ]] || fail "$which zero divisor exited $status"
    reason=division
    if [[ $which == rem || $which == i32 ]]; then reason=remainder; fi
    grep -qx "panic: $reason by zero" "$out/widths-$which.err" ||
        fail "$which zero divisor: $(cat "$out/widths-$which.err")"
done

ABLA_TEST_FAST_BUILDS=0 "$compiler" build "$cases/bounds.ab" -o "$out/bounds"
expect_panic() {
    local which=$1 message=$2 status
    set +e
    "$out/bounds" "$which" > /dev/null 2> "$out/bounds-$which.err"
    status=$?
    set -e
    [[ $status -eq 101 ]] || fail "$which exited $status"
    grep -qxF "panic: $message" "$out/bounds-$which.err" ||
        fail "$which: $(cat "$out/bounds-$which.err")"
    if [[ -n ${3:-} ]]; then
        printf 'panic: %s\nat bounds.ab:%s\n' "$message" "$3" |
            cmp - "$out/bounds-$which.err" || fail "$which location"
    fi
}
expect_panic array-read "index 5 out of bounds for array of size 3" 12:43
expect_panic array-write "index 5 out of bounds for array of size 3" 13:33
expect_panic array-negative "index -5 out of bounds for array of size 3" 14:47
expect_panic string-array "index 5 out of bounds for array of size 2" 15:42
expect_panic string-array-write "index -1 out of bounds for array of size 2" 16:40
expect_panic bool-array "index 5 out of bounds for array of size 1" 17:43
expect_panic string-index "index 6 out of bounds for string of size 5" 18:45
expect_panic slice "slice 3..10 out of bounds for string of size 5" 19:35
expect_panic slice-reversed "slice 4..2 out of bounds for string of size 5" 20:44
expect_panic truncate "truncate to a negative size (-1)"
expect_panic filled "filledArray with a negative size (-4)"
[[ $("$out/bounds") == ok ]] || fail "bounds without a panic"

# The fast runtime reads dense integer arrays directly. Both out-of-range
# directions must use the same panic as the optimized reader.
"$compiler" build "$cases/bounds.ab" --fast -o "$out/bounds-fast"
for which in array-read array-negative; do
    status=0
    "$out/bounds-fast" "$which" > /dev/null 2> "$out/fast-$which.err" || status=$?
    [[ $status == 101 ]] || fail "$which (--fast) exited $status"
    head -n 1 "$out/bounds-$which.err" | cmp - <(head -n 1 "$out/fast-$which.err") ||
        fail "$which (--fast) changed the panic message"
done

# A second file and a byte column too large for the low byte of the site.
printf 'fun far(xs: array<int>, i: int): int =\n%300sxs[i]\n' '' > "$out/wide.ab"
printf 'import "wide.ab"\nfun main: int = far([0], 1)\n' > "$out/caller.ab"
ABLA_TEST_FAST_BUILDS=0 "$compiler" build "$out/caller.ab" -o "$out/caller"
status=0
"$out/caller" 2> "$out/caller.err" || status=$?
[[ $status == 101 ]] || fail "wide column exited $status"
printf 'panic: index 1 out of bounds for array of size 1\nat wide.ab:2:301\n' |
    cmp - "$out/caller.err" || fail "wide column"

# A panic on any thread or coroutine ends the whole process at once, built and
# under `ablac run`.
"$compiler" build "$cases/concurrent.ab" -o "$out/concurrent"
for which in main thread task generator thread-panic; do
    message='panic: index 5 out of bounds for array of size 2'
    [[ $which == thread-panic ]] && message='panic: from a thread'
    for mode in built run; do
        set +e
        if [[ $mode == built ]]; then
            "$out/concurrent" "$which" > "$out/concurrent.out" 2> "$out/concurrent.err"
        else
            "$compiler" run "$cases/concurrent.ab" -- "$which" \
                > "$out/concurrent.out" 2> "$out/concurrent.err"
        fi
        status=$?
        set -e
        [[ $status -eq 101 ]] || fail "$which ($mode) exited $status"
        grep -qxF "$message" "$out/concurrent.err" ||
            fail "$which ($mode): $(head -3 "$out/concurrent.err")"
        ! grep -q finished "$out/concurrent.out" || fail "$which ($mode) went on"
    done
done

# A debug build prints the stack after the panic.
"$compiler" build "$cases/bounds.ab" -o "$out/bounds-debug" -g
set +e
"$out/bounds-debug" array-read > /dev/null 2> "$out/bounds-debug.err"
status=$?
set -e
[[ $status -eq 101 ]] || fail "debug build exited $status"
if grep -q "^at " "$out/bounds-debug.err"; then fail "unexpected location before stack"; fi
grep -qx 'panic: index 5 out of bounds for array of size 3' "$out/bounds-debug.err" ||
    fail "debug build message"
grep -q '^stack ' "$out/bounds-debug.err" || fail "debug build printed no stack"

# A --backtrace build is a release build that prints the stack too, each frame named from its table.
"$compiler" build "$cases/bounds.ab" -o "$out/bounds-backtrace" --backtrace
set +e
"$out/bounds-backtrace" array-read > /dev/null 2> "$out/bounds-backtrace.err"
status=$?
set -e
[[ $status -eq 101 ]] || fail "--backtrace build exited $status"
if grep -q "^at " "$out/bounds-backtrace.err"; then fail "unexpected location before stack"; fi
grep -qx 'panic: index 5 out of bounds for array of size 3' "$out/bounds-backtrace.err" ||
    fail "--backtrace build message"
grep -q '^0x[0-9a-f]* in main$' "$out/bounds-backtrace.err" ||
    fail "--backtrace build named no main: $(head -12 "$out/bounds-backtrace.err")"
# Under the suite (ABLA_TEST_FAST_BUILDS=1) the line above is still a release build; --fast names its frames too.
"$compiler" build "$cases/bounds.ab" -o "$out/bounds-backtrace-fast" --fast --backtrace --no-debug
set +e
"$out/bounds-backtrace-fast" array-read > /dev/null 2> "$out/bounds-backtrace-fast.err"
set -e
grep -q '^0x[0-9a-f]* in main$' "$out/bounds-backtrace-fast.err" ||
    fail "--fast --backtrace build named no main: $(head -12 "$out/bounds-backtrace-fast.err")"

# macOS: what a handler is given for a raised, a killed and a real SIGSEGV (si_code, si_addr, the exception syndrome),
# printed for the log: the facts a fault is told from a sent signal by. Informational; it never fails the test.
if [[ $(uname -s) == Darwin ]]; then
    if "${ABLA_MACOS_CLANG:-clang}" "$cases/siginfo-probe.c" -o "$out/siginfo-probe" 2> "$out/siginfo-probe.err"; then
        for mode in raise kill store; do
            printf 'siginfo probe (%s, %s): %s\n' "$(uname -m)" "$mode" \
                "$("$out/siginfo-probe" "$mode" 2>&1 || true)" >&2
        done
    else
        printf 'siginfo probe: not built: %s\n' "$(head -3 "$out/siginfo-probe.err")" >&2
    fi
fi

# macOS: ctScrubStack8192 in a pthread with about 6 KiB of stack left (tests/cases/ct/scrub-near-limit-macos.ab) stops
# at the end of the stack instead of writing into the guard page under it, and still zeroes what lies between. On Apple
# Silicon the stack pointer is read with its own template. (Linux runs the same check in tools/test-ct.sh.)
if [[ $(uname -s) == Darwin ]]; then
    scrub_source="$project_root/tests/cases/ct/scrub-near-limit-macos.ab"
    if [[ $(uname -m) == arm64 ]]; then
        sed -e 's/stackPointer("movq %rsp, $0", "=r")/stackPointer("mov $0, sp", "=r")/' "$scrub_source" > "$out/scrub-near-limit-macos.ab"
        grep 'stackPointer("mov $0, sp"' "$out/scrub-near-limit-macos.ab" > /dev/null || fail "the Apple Silicon template was not put in"
        scrub_source="$out/scrub-near-limit-macos.ab"
    fi
    "$compiler" build "$scrub_source" -o "$out/scrub-near-limit"
    set +e
    "$out/scrub-near-limit" > "$out/scrub-near-limit.out" 2>&1
    scrub_status=$?
    set -e
    [[ $scrub_status -eq 0 ]] || fail "ctScrubStack8192 near the stack limit exited $scrub_status: $(head -3 "$out/scrub-near-limit.out")"
    grep -qx 'scrub near the limit: wiped down to the stack'"'"'s end with 6144 bytes or less left' "$out/scrub-near-limit.out" ||
        fail "ctScrubStack8192 near the stack limit: $(head -3 "$out/scrub-near-limit.out")"
fi

# A stack overflow panics; another SIGSEGV still ends the process by the signal.
for flags in "" "-g" "--backtrace"; do
    "$compiler" build "$cases/stack.ab" -o "$out/stack" $flags
    set +e
    "$out/stack" overflow > /dev/null 2> "$out/stack-overflow.err"
    overflow_status=$?
    "$out/stack" segv > /dev/null 2> "$out/stack-segv.err"
    segv_status=$?
    set -e
    [[ $overflow_status -eq 101 ]] || fail "stack overflow$flags exited $overflow_status"
    grep -qx 'panic: stack overflow' "$out/stack-overflow.err" ||
        fail "stack overflow$flags: $(head -3 "$out/stack-overflow.err")"
    # On a thread the main thread started, the same panic (#831: the thread has a signal stack of its own).
    set +e
    "$out/stack" thread-overflow > /dev/null 2> "$out/stack-thread-overflow.err"
    thread_status=$?
    set -e
    [[ $thread_status -eq 101 ]] || fail "a thread's stack overflow$flags exited $thread_status"
    grep -qx 'panic: stack overflow' "$out/stack-thread-overflow.err" ||
        fail "a thread's stack overflow$flags: $(head -3 "$out/stack-thread-overflow.err")"
    [[ $segv_status -eq 139 ]] || fail "SIGSEGV$flags exited $segv_status"
    ! grep -q 'stack overflow' "$out/stack-segv.err" ||
        fail "SIGSEGV$flags taken for a stack overflow"
    # A bad access (the kernel's SIGSEGV) says where it was in a release build, which has no stack to print; a sent
    # one (above) has no address and says nothing of one. A debug build prints its fault report and the stack.
    set +e
    "$out/stack" store > /dev/null 2> "$out/stack-store.err"
    store_status=$?
    set -e
    [[ $store_status -eq 139 ]] || fail "a bad store$flags exited $store_status"
    if [[ $flags == "" ]]; then
        grep -qx 'fatal signal: a bad memory access at 0x0000000000000010' "$out/stack-store.err" ||
            fail "a bad store in a release build: $(head -3 "$out/stack-store.err")"
        ! grep -q 'bad memory access' "$out/stack-segv.err" || fail "a sent SIGSEGV named an address"
        # On Linux it names the faulting instruction and the load address, which `ablac symbolize` turns into the
        # function: one crash with no core (run-limited.sh allows none) says where it was.
        # (bad-store.ab's function keeps its name in a release build, as a symbol table names it.)
        if [[ $(uname -s) == Linux ]]; then
            "$compiler" build "$cases/bad-store.ab" -o "$out/bad-store"
            set +e
            "$out/bad-store" > /dev/null 2> "$out/bad-store.err"
            bad_store_status=$?
            set -e
            [[ $bad_store_status -eq 139 ]] || fail "bad-store exited $bad_store_status"
            grep -qx 'fatal signal: a bad memory access at 0x0000000000000010' "$out/bad-store.err" &&
                grep -qx 'the faulting instruction (ablac symbolize <program> names it):' "$out/bad-store.err" &&
                grep -qx '0x[0-9a-f]\{16\}' "$out/bad-store.err" &&
                grep -qx 'load address 0x[0-9a-f]\{16\}' "$out/bad-store.err" ||
                fail "a bad store in a release build named no instruction: $(head -5 "$out/bad-store.err")"
            if command -v llvm-symbolizer > /dev/null 2>&1; then
                "$compiler" symbolize "$out/bad-store" "$out/bad-store.err" > "$out/bad-store.symbolized" ||
                    fail "symbolize failed on a bad store's report: $(cat "$out/bad-store.err")"
                grep -q '^#0 abla_test_bad_store ' "$out/bad-store.symbolized" ||
                    fail "a bad store's instruction is not in badStore: $(cat "$out/bad-store.err" "$out/bad-store.symbolized")"
            fi
            # An instruction outside the program (a shared library's, as libLLVM's in the compiler) is named by its
            # file and its offset from where the file is loaded, read from /proc/self/maps: library-fault.ab maps a
            # file with a bad load at byte 32 and calls it.
            if [[ $(uname -m) == x86_64 ]]; then
                "$compiler" build "$cases/library-fault.ab" -o "$out/library-fault"
                set +e
                code_file="$(cd "$out" && pwd -P)/library-fault.code"
                "$out/library-fault" "$code_file" > "$out/library-fault.out" 2> "$out/library-fault.err"
                library_status=$?
                set -e
                [[ $library_status -eq 139 ]] ||
                    fail "library-fault exited $library_status: $(cat "$out/library-fault.out" "$out/library-fault.err")"
                grep -qx 'fatal signal: a bad memory access at 0x0000000000000010' "$out/library-fault.err" &&
                    grep -qx 'the faulting instruction, outside the program (a shared library'"'"'s):' "$out/library-fault.err" &&
                    grep -qxF "$code_file + 0x0000000000000020" "$out/library-fault.err" ||
                    fail "a fault in a mapped file did not name it: $(cat "$out/library-fault.err")"
            fi
        fi
    else
        # Its fault report names the address too, then prints the stack; a sent SIGSEGV's says what it may be.
        grep -qx 'fatal signal: a bad memory access at 0x0000000000000010' "$out/stack-store.err" ||
            fail "a bad store$flags: $(head -3 "$out/stack-store.err")"
        grep -q '^stack ' "$out/stack-store.err" || fail "a bad store$flags printed no stack"
        grep -qx 'fatal signal: a trap, a bad memory access or an abort' "$out/stack-segv.err" ||
            fail "a sent SIGSEGV$flags: $(head -3 "$out/stack-segv.err")"
    fi
    # Nor does one sent with macOS's SI_USER code (0x10001) and an si_addr, as macOS sends kill's, in any build
    # (Linux only: queued by rt_sigqueueinfo to itself).
    if [[ $(uname -s) == Linux ]]; then
        "$compiler" build "$cases/sent-code.ab" -o "$out/sent-code" $flags
        set +e
        "$out/sent-code" "$(uname -m)" > /dev/null 2> "$out/sent-code.err"
        sent_status=$?
        set -e
        [[ $sent_status -eq 139 ]] || fail "a SIGSEGV sent with SI_USER 0x10001$flags exited $sent_status"
        ! grep -q 'bad memory access at' "$out/sent-code.err" ||
            fail "a SIGSEGV sent with SI_USER 0x10001$flags named an address"
    fi
    # Its stack starts at the faulting instruction, named, not in the handler that prints it.
    if [[ $flags == --backtrace ]]; then
        grep -A1 '^stack ' "$out/stack-store.err" | grep '^0x[0-9a-f]* in [^ ]* (the faulting instruction)$' > /dev/null ||
            fail "a bad store$flags named no faulting function: $(head -8 "$out/stack-store.err")"
        ! grep -q ' in abla_runtime_stack_fault$' "$out/stack-store.err" ||
            fail "a bad store$flags walked the signal handler's frame"
    fi
    [[ $("$out/stack") == "ok 500" ]] || fail "stack$flags without an overflow"
done

# x86-64 Linux installs the guard with the kernel's rt_sigaction and sigaltstack
# (no libc): the handler, SA_RESTORER and the rt_sigreturn trampoline, and the
# alternate stack, are read back from the kernel in every build mode. The
# overflow above runs the handler on that stack; the SIGSEGV above returns
# through the restorer before the default action ends the process.
if [[ $(uname -s) == Linux && $(uname -m) == x86_64 ]]; then
    for flags in "" "-g" "--fast"; do
        "$compiler" build "$cases/stack-guard.ab" -o "$out/stack-guard" $flags
        status=0
        "$out/stack-guard" || status=$?
        [[ $status -eq 0 ]] || fail "stack guard kernel interface$flags: check $status"
    done
fi

# A debug build's fault handler returns (through rt_sigreturn on x86-64 Linux,
# on its own stack frame chain) and restores the default action: the first
# SIGABRT prints the report and execution continues, the second ends the process.
if [[ $(uname -s) == Linux ]]; then
    # -g, not --fast: under ABLA_DEBUG=0 (the suite's setting) a --fast build has no debug runtime.
    for flags in "-g"; do
        "$compiler" build "$cases/fault-return.ab" -o "$out/fault-return" $flags
        set +e
        "$out/fault-return" > "$out/fault-return.out" 2> "$out/fault-return.err"
        status=$?
        set -e
        [[ $status -eq 134 ]] || fail "debug fault$flags exited $status"
        [[ $(cat "$out/fault-return.out") == $'before\nafter the first' ]] ||
            fail "debug fault$flags: output $(cat "$out/fault-return.out")"
        [[ $(grep -c '^fatal signal' "$out/fault-return.err") -eq 1 ]] ||
            fail "debug fault$flags: one report expected: $(head -3 "$out/fault-return.err")"
        grep -q '^stack ' "$out/fault-return.err" || fail "debug fault$flags printed no stack"
    done
fi

# Under `#`: positioned errors with the same text.
set +e
"$compiler" build "$cases/compile-time-panics.ab" -o "$out/compile-time-panics" \
    > "$out/compile-time-panics.err" 2>&1
status=$?
set -e
[[ $status -ne 0 ]] || fail "compile-time panics compiled"
for message in \
    'error[E_EVAL_DIVISION_BY_ZERO]: division by zero' \
    'error[E_EVAL_DIVISION_BY_ZERO]: remainder by zero' \
    'error[E_EVAL_OUT_OF_BOUNDS]: index 5 out of bounds for array of size 3' \
    'error[E_EVAL_OUT_OF_BOUNDS]: index -1 out of bounds for string of size 3' \
    'error[E_EVAL_OUT_OF_BOUNDS]: slice 3..10 out of bounds for string of size 5' \
    'error[E_EVAL_OUT_OF_BOUNDS]: truncate to a negative size (-1)' \
    'error[E_EVAL_OUT_OF_BOUNDS]: index 3 out of bounds for array of size 1' \
    'error[E_EVAL_OUT_OF_BOUNDS]: filledArray with a negative size (-2)'; do
    grep -qF "$message" "$out/compile-time-panics.err" ||
        fail "missing under #: $message"
done
[[ $(grep -c 'E_EVAL_DIVISION_BY_ZERO' "$out/compile-time-panics.err") -eq 2 ]] ||
    fail "expected two divisions by zero under #"

# A constant zero divisor; an order of something that has none.
set +e
"$compiler" build "$cases/invalid-division-zero.ab" -o "$out/invalid" \
    > "$out/division-zero.err" 2>&1
division_status=$?
"$compiler" build "$cases/invalid-ordering.ab" -o "$out/invalid" \
    > "$out/ordering.err" 2>&1
ordering_status=$?
set -e
[[ $division_status -ne 0 && $ordering_status -ne 0 ]] ||
    fail "invalid programs compiled"
[[ $(grep -c 'division.zero@' "$out/division-zero.err") -eq 5 ]] ||
    fail "division.zero: $(cat "$out/division-zero.err")"
[[ $(grep -c 'comparison.type' "$out/ordering.err") -eq 4 ]] ||
    fail "comparison.type: $(cat "$out/ordering.err")"

# WebAssembly, where the division instructions trap by themselves.
if command -v node > /dev/null; then
    (cd "$project_root" && "$compiler" build "$cases/wasm/build.ab" \
        -o "$out/wasm-driver")
    "$out/wasm-driver"
    node "$cases/wasm/run.mjs" "$out/runtime-checks.wasm"
fi
echo "runtime checks: division, bounds and string order agree at run time and under #"

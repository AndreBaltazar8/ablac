#!/usr/bin/env bash
# The calls a macOS program issues by BSD system call (#811, platform/darwin's
# __ablaRuntimeDarwinSyscall), exercised one by one through the portable surface:
# each program of tests/cases/darwin-syscalls prints "name: ok (value)" per call and exits 7
# when all are right: main.ab (files and descriptors), sockets.ab (sockets), process.ab (fork, execve, wait4, kill, setpgid), kqueue.ab (epoll
# on kqueue), translate.ab (the pure translations of the socket layer, no system call). The
# same programs run on Linux, where the numbers are the kernel's, so a difference in the macOS
# job names the call. Usage: tools/test-darwin-syscalls.sh [compiler]
set -uo pipefail
compiler=${1:-build/ablac}
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/darwin-syscalls
mkdir -p "$out"
failed=0
for program in main sockets kqueue process signals translate; do
    if ! "$compiler" build "tests/cases/darwin-syscalls/$program.ab" -o "$out/$program" --no-cache > "$out/$program.build.log" 2>&1; then
        echo "darwin syscalls: $program did not build:" >&2
        cat "$out/$program.build.log" >&2
        exit 1
    fi
    (
        # sockets.ab uses dup2 to 1100 and 1101. A service often starts at 1024.
        if [[ $program == sockets ]]; then
            soft=$(ulimit -S -n)
            hard=$(ulimit -H -n)
            if [[ $soft != unlimited && $soft -lt 1102 ]]; then
                if [[ $hard == unlimited || $hard -ge 1102 ]]; then
                    ulimit -S -n 1102 || exit 1
                else
                    ulimit -S -n "$hard" || exit 1
                fi
            fi
        fi
        exec "$out/$program"
    ) > "$out/$program.out" 2> "$out/$program.err"
    status=$?
    echo "== $program"
    cat "$out/$program.out"
    if [[ -s $out/$program.err ]]; then echo "stderr:"; cat "$out/$program.err"; fi
    if [[ $status -ne 7 ]] || grep -q FAIL "$out/$program.out"; then
        echo "darwin syscalls: $program: exit status $status (7 expected)" >&2
        failed=1
    fi
done
# The fault handlers (#811 group 6): the alternate stack, sigaction and the program's own
# trampoline. A deliberate stack overflow must print the guard's report and exit 101; a
# SIGSEGV that is no overflow must end the process by the signal (139); a debug build
# reports the stack too. Each check names itself.
for flags in "" "-g"; do
    if ! "$compiler" build tests/cases/runtime-checks/stack.ab -o "$out/stack" --no-cache $flags > "$out/stack.build.log" 2>&1; then
        echo "darwin syscalls: stack$flags did not build:" >&2; cat "$out/stack.build.log" >&2; exit 1
    fi
    "$out/stack" overflow > /dev/null 2> "$out/stack-overflow.err"; overflow=$?
    { "$out/stack" segv > /dev/null 2> "$out/stack-segv.err"; } 2> /dev/null; segv=$?
    if [[ $overflow -eq 101 ]] && grep -qx 'panic: stack overflow' "$out/stack-overflow.err"; then
        echo "fault stack overflow$flags: ok"
    else
        echo "darwin syscalls: stack overflow$flags: exit $overflow (101 expected): $(head -3 "$out/stack-overflow.err")" >&2; failed=1
    fi
    if [[ $segv -eq 139 ]] && ! grep -q 'stack overflow' "$out/stack-segv.err"; then
        echo "fault segv$flags: ok"
    else
        echo "darwin syscalls: segv$flags: exit $segv (139 expected)" >&2; failed=1
    fi
    : # A debug build reports a fault that is no overflow (write by system call), then the
    # default action ends the process by the signal (restore + raise by system call).
    if [[ -n $flags ]]; then
        if grep -q '^fatal signal' "$out/stack-segv.err"; then
            echo "fault report$flags: ok"
        else
            echo "darwin syscalls: fault report$flags: no 'fatal signal' line: $(head -3 "$out/stack-segv.err")" >&2; failed=1
        fi
    fi
    # A debug build's stack report (the frame-pointer walk, no libSystem backtrace on macOS):
    # a header, return addresses as 0x and sixteen hex digits (the overflowed recursion gives
    # many), and the load address.
    if [[ -n $flags ]]; then
        frames=$(grep -c '^0x[0-9a-f]\{16\}$' "$out/stack-overflow.err")
        if [[ $frames -ge 3 ]] && grep -q '^stack (' "$out/stack-overflow.err" &&
            grep -q '^load address 0x[0-9a-f]\{16\}$' "$out/stack-overflow.err"; then
            echo "fault backtrace$flags: ok ($frames frames)"
        else
            echo "darwin syscalls: backtrace$flags: $frames frames, no header or load address: $(head -4 "$out/stack-overflow.err")" >&2; failed=1
        fi
    fi
done
[[ $failed -eq 0 ]] || exit 1
echo 'darwin syscalls: every call agrees'

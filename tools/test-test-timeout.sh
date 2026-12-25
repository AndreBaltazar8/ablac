#!/usr/bin/env bash
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
work=$(mktemp -d)
watch=
trap 'if [[ -n $watch ]]; then kill "$watch" 2>/dev/null || true; fi; rm -rf "$work"' EXIT
cd "$work"
echo 'fun main: int = 0' >pass.test.ab
usage() {
    local status=0
    "$compiler" test --timeout "$1" pass.test.ab >out 2>&1 || status=$?
    [[ $status == 2 && ! -d build ]]
}
if [[ $(uname) != Linux ]]; then
    usage 1
    grep -F 'requires Linux' out
    exit 0
fi
# build/ablac is the development launcher. Its supervisors take a signal sent
# to the started process, so signal the compiler itself.
if [[ -x $compiler.bin ]]; then
    compiler=$compiler.bin
    export ABLA_SYSROOT=${ABLA_SYSROOT:-$root}
fi
for value in 0 -1 +2 2x 18446744073709551617; do
    usage "$value"
    grep -F 'positive whole number' out
done
cat >loop.test.ab <<'AB'
import "abla/io"
fun main: int {
    println("before the loop")
    eprintln("before the deadline")
    while (true) {}
    0
}
AB
cat >tree.test.ab <<'AB'
import "abla/sys/linux/process"
fun main: int = linuxCommand("sh").argument("tree.sh").execute()
AB
cat >tree.sh <<'SH'
# The leader exits on TERM. Its child ignores it and holds the stderr pipe.
echo $$ >leader
(trap '' TERM; exec sleep 90) &
echo $! >grandchild
wait
SH
gone() {
    local pid
    pid=$(cat "$1")
    for _ in {1..120}; do
        [[ ! -e /proc/$pid/stat ]] && return
        if grep -F ') Z ' "/proc/$pid/stat" >/dev/null 2>&1; then return; fi
        sleep .05
    done
    echo "$1 ($pid) survived" >&2
    exit 1
}
status=0
timeout -k 5 120 "$compiler" test -v --timeout 2 loop.test.ab tree.test.ab pass.test.ab >out 2>&1 || status=$?
cat out
[[ $status == 1 ]]
grep -Fx 'FAIL tree.test.ab (timeout after 2s)' out
grep -Fx 'PASS pass.test.ab' out
grep -Fx '1 passed, 2 failed' out
awk '/^before the loop$/{a=1} /^before the deadline$/{b=1}
     /^FAIL loop.test.ab \(timeout after 2s\)$/{ok=a && b} END {exit !ok}' out
gone leader
gone grandchild

# A test can close stderr and keep running. A real exit 124 is not a timeout.
echo 'trap "" TERM; exec 2>&-; exec sleep 90' >tree.sh
echo 'fun main: int = 124' >exit.ab
status=0
timeout -k 5 90 "$compiler" test --each --timeout 2 tree.test.ab exit.ab >out 2>&1 || status=$?
[[ $status == 1 ]]
grep -Fx 'FAIL tree.test.ab (timeout after 2s)' out
grep -Fx 'FAIL exit.ab (exit 124)' out

# Interrupt the runner after the child and grandchild start. The supervisor
# must still clean up if the runner has already died.
cat >tree.sh <<'SH'
echo $$ >leader
(trap '' TERM; exec sleep 90) &
echo $! >grandchild
wait
SH
for signal in SIGINT SIGHUP watch; do
    rm -f leader grandchild
    timeout -k 5 90 node --input-type=module - "$compiler" "$signal" <<'JS'
import assert from 'node:assert/strict'
import {spawn} from 'node:child_process'
import {once} from 'node:events'
import {existsSync} from 'node:fs'
import {setTimeout as delay} from 'node:timers/promises'
const [compiler, mode] = process.argv.slice(2)
const options = mode === 'watch' ? ['--watch'] : []
const signal = mode === 'watch' ? 'SIGTERM' : mode
const child = spawn(compiler, ['test', ...options, '--timeout', '60', 'tree.test.ab'], {stdio:'inherit'})
const exit = once(child, 'exit')
while (!existsSync('grandchild') && child.exitCode === null) await delay(50)
assert.ok(existsSync('grandchild'))
child.kill(signal)
assert.equal((await exit)[1], signal)
JS
    gone leader
    gone grandchild
done

# An escaped descendant may still hold stderr when the leader exits.
if command -v setsid >/dev/null; then
    cat >tree.sh <<'SH'
setsid sh -c 'echo $$ >escaped; exec sleep 60' &
while ! test -s escaped; do sleep .05; done
SH
    timeout -k 2 40 "$compiler" test --timeout 5 tree.test.ab
    kill "$(cat escaped)"
fi

# A terminal read must not stop the child. In a pty compare the terminal's
# foreground group on either side of the command.
echo 'read -r word; test "$word" = hello && echo stdin-ok' >tree.sh
if command -v script >/dev/null && command -v ps >/dev/null; then
    export compiler
    printf 'hello\n' | timeout 90 script -qec '
        before=$(ps -o tpgid= -p $$)
        "$compiler" test --timeout 5 tree.test.ab || exit 1
        test "$(ps -o tpgid= -p $$)" = "$before"
    ' /dev/null >out
else
    printf 'hello\n' | "$compiler" test --timeout 5 tree.test.ab >out
fi
grep -F 'stdin-ok' out

# Timeout counts as a failed watch run. Saving a fix must still work.
"$compiler" test --watch --timeout 1 loop.test.ab >out 2>&1 &
watch=$!
until_line() {
    for _ in {1..900}; do
        if grep -F "$1" out >/dev/null; then return; fi
        kill -0 "$watch" 2>/dev/null || break
        sleep .1
    done
    cat out >&2
    exit 1
}
until_line 'ablac test --watch: failed'
grep -Fx 'FAIL loop.test.ab (timeout after 1s)' out
cp pass.test.ab loop.test.ab
until_line 'ablac test --watch: passed'
kill "$watch"
wait "$watch" || true
watch=
echo 'test deadlines passed'

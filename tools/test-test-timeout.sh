#!/usr/bin/env bash
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# CI passes a bare stage compiler and the programs run in a temporary directory.
export ABLA_SYSROOT=${ABLA_SYSROOT:-$root}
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
host=$(uname)
if [[ $host != Linux && $host != Darwin ]]; then
    usage 1
    grep -F 'requires Linux or macOS' out
    exit 0
fi
if [[ $host == Darwin ]]; then
    for tool in script ps node; do
        command -v "$tool" >/dev/null || { echo "macOS deadline tests require $tool" >&2; exit 1; }
    done
fi
# A harness deadline even on a stock Mac without GNU timeout. The command
# keeps the caller's streams, including a here-document or the PTY input.
bounded() {
    node -e '
        const {spawnSync} = require("node:child_process")
        const [seconds, command, ...args] = process.argv.slice(1)
        const r = spawnSync(command, args, {stdio:"inherit", timeout:Number(seconds)*1000, killSignal:"SIGKILL"})
        if (r.error || r.signal) {
            console.error(r.error || command + " ended by " + r.signal)
            process.exit(125)
        }
        process.exitCode = r.status
    ' "$@"
}
# build/ablac is the development launcher. Its supervisors take a signal sent
# to the started process, so signal the compiler itself.
if [[ -x $compiler.bin ]]; then
    compiler=$compiler.bin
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
cp tree.sh tree-script
gone() {
    local pid
    pid=$(cat "$1")
    for _ in {1..120}; do
        if [[ $host == Darwin ]]; then
            if ! kill -0 "$pid" 2>/dev/null; then return; fi
            if ps -o stat= -p "$pid" | grep -E '^[[:space:]]*Z' >/dev/null; then return; fi
        else
            [[ ! -e /proc/$pid/stat ]] && return
            if grep -F ') Z ' "/proc/$pid/stat" >/dev/null 2>&1; then return; fi
        fi
        sleep .05
    done
    echo "$1 ($pid) survived" >&2
    exit 1
}
status=0
bounded 120 "$compiler" test -v --timeout 2 loop.test.ab tree.test.ab pass.test.ab >out 2>&1 || status=$?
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
bounded 90 "$compiler" test --each --timeout 2 tree.test.ab exit.ab >out 2>&1 || status=$?
[[ $status == 1 ]]
grep -Fx 'FAIL tree.test.ab (timeout after 2s)' out
grep -Fx 'FAIL exit.ab (exit 124)' out

# Interrupt the runner after the child and grandchild start. The supervisor
# must still clean up if the runner has already died.
cp tree-script tree.sh
for signal in SIGINT SIGHUP SIGKILL watch; do
    rm -f leader grandchild
    bounded 90 node --input-type=module - "$compiler" "$signal" <<'JS'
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
while (!existsSync('grandchild') && child.exitCode === null && child.signalCode === null) await delay(50)
assert.ok(existsSync('grandchild'))
child.kill(signal)
assert.equal((await exit)[1], signal)
JS
    gone leader
    gone grandchild
done

# An escaped descendant may still hold stderr when the leader exits.
cat >tree.sh <<'SH'
node -e '
    const child = require("node:child_process").spawn("sleep", ["60"], {detached:true, stdio:"inherit"})
    require("node:fs").writeFileSync("escaped", String(child.pid))
    child.unref()
'
SH
bounded 40 "$compiler" test --timeout 5 tree.test.ab
kill "$(cat escaped)"

# Keep input open until the session ends. BSD script has a positional
# command and does not propagate its status, so check the child's output.
# Node's pipes are sockets, which BSD script refuses as its input: cat gives it
# a real pipe, and ends only when the session has.
terminal() {
    rm -f finished
    bounded 90 node --input-type=module - "$host" "$1" <<'JS'
import assert from 'node:assert/strict'
import {spawn} from 'node:child_process'
import {once} from 'node:events'
import {existsSync} from 'node:fs'
import {setTimeout as delay} from 'node:timers/promises'
const [host, mode] = process.argv.slice(2)
const args = host === 'Darwin' ? ['-q', '/dev/null', 'sh', 'terminal.sh', mode]
    : ['-qec', 'sh terminal.sh ' + mode, '/dev/null']
const child = spawn('sh', ['-c', 'cat | { script "$@"; touch finished; }', 'sh', ...args], {stdio:['pipe', 'inherit', 'inherit']})
const exit = once(child, 'exit')
const marker = mode === 'read' ? 'reading' : 'grandchild'
while (!existsSync(marker) && !existsSync('finished')) await delay(50)
const reached = existsSync(marker)
if (reached) child.stdin.write(mode === 'read' ? 'hello\n' : '\x03')
while (!existsSync('finished')) await delay(50)
child.stdin.end()
await exit
assert.ok(reached, 'terminal did not reach ' + marker)
JS
}

# A terminal read must not stop the child. In a pty compare the terminal's
# foreground group on either side of the command.
echo 'touch reading; read -r word; test "$word" = hello && echo stdin-ok' >tree.sh
if command -v script >/dev/null && command -v ps >/dev/null; then
    export compiler
    cat >terminal.sh <<'SH'
set -eu
if test "$1" = interrupt; then
    echo $$ >runner
    exec "$compiler" test --timeout 60 tree.test.ab
fi
before=$(ps -o tpgid= -p $$)
test -n "$before"
"$compiler" test --timeout 5 tree.test.ab
test "$(ps -o tpgid= -p $$)" = "$before"
echo foreground-ok
SH
    terminal read >out
    grep -F 'foreground-ok' out
    rm -f leader grandchild
    cp tree-script tree.sh
    terminal interrupt >interrupt.out
    gone runner
    gone leader
    gone grandchild
    if grep -F 'timeout after' interrupt.out; then exit 1; fi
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
cp pass.test.ab fixed && mv fixed loop.test.ab
until_line 'ablac test --watch: passed'
kill "$watch"
wait "$watch" || true
watch=
echo 'test deadlines passed'

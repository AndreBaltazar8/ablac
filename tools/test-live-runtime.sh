#!/usr/bin/env bash
# The suite may run a dynamic compiler or a static artifact without its package.
# Exercise the split with the profiled artifact and its verified host template.
set -euo pipefail
cd "$(dirname "$0")/.."
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler=$PWD/$compiler
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export ABLA_SYSROOT=$work ABLA_STDLIB=$PWD/stdlib ABLA_CACHE_DIR=$work/cache
export ABLA_LIVE_TRACE=1 ABLA_JIT_CACHE_TRACE=1
ln -s "$PWD/stdlib" "$work/stdlib"
ln -s "$PWD/runtime" "$work/runtime"
mkdir "$work/orc-runtime-v1"
host=$work/orc-runtime-v1/host.ab
hello=tests/cases/tour/01-hello.ab
require_split() {
    if ! grep -Fxq "live: verified split runtime" "$1" || grep -q "unsplit fallback" "$1"; then
        cat "$1" >&2
        exit 1
    fi
}
test_split_runtime() {
run_hello() {
    "$compiler" run --fast --offline "$hello" >"$work/out" 2>"$work/err" || { cat "$work/err"; exit 1; }
    [[ $(cat "$work/out") == 'Hello, Abla!' ]]
}
if [[ $# -lt 2 || ${2:-} == --dynamic ]]; then
    echo invalid >"$host"
    run_hello
    if grep -q "verified split runtime" "$work/err"; then cat "$work/err"; exit 1; fi
    if [[ ${2:-} == --dynamic ]] && grep -q "unsplit fallback" "$work/err"; then cat "$work/err"; exit 1; fi
    echo 'live runtime: unsplit launch without a usable template'
    exit 0
fi
template=$2
# For a generated entry built with the digest hook assignment omitted. A
# valid template and embedded object alone must never authorize the split.
if [[ ${3:-} == --unregistered ]]; then
    cp "$template" "$host"
    run_hello
    grep -q "unsplit fallback" "$work/err"
    if grep -q "verified split runtime" "$work/err"; then cat "$work/err"; exit 1; fi
    echo "live runtime: unregistered host digest refused"
    exit 0
fi
if tools/compiler-profile/build.sh "$compiler" "$work/invalid" "$work/missing" >"$work/log" 2>&1; then
    echo 'static entry accepted a missing ORC payload' >&2
    exit 1
fi
grep -q 'missing or damaged ORC payload' "$work/log"
cp "$template" "$host"
for trace in stored hit; do
    run_hello
    require_split "$work/err"
    grep -q "\[jit-cache\] $trace " "$work/err"
done
printf '!' | dd of="$host" bs=1 seek=8192 conv=notrunc status=none
run_hello
grep -q 'unsplit fallback' "$work/err"
rm "$host"
run_hello
grep -q 'unsplit fallback' "$work/err"
cp "$template" "$host"
cp tests/cases/live-runtime/identity.ab.in "$work/identity.ab"
"$compiler" run --fast --offline "$work/identity.ab" -- "$host" >"$work/result" 2>"$work/log"
require_split "$work/log"
grep -q 'E_LIVE_RUNTIME:' "$work/result"
cmp "$host" "$template"
# The existing fixture includes a failed initializer, recovery, globals under
# collection and a lambda introduced and dropped by a later generation.
for trace in stored hit; do
    cp tests/cases/live-jit/reload.ab "$work/reload.ab"
    status=0
    "$compiler" run --fast --offline "$work/reload.ab" -- "$work/reload.ab" >"$work/result" 2>"$work/log" || status=$?
    if [[ $status != 42 ]] || grep -q ': FAIL' "$work/result"; then
        tail -n 10 "$work/result" "$work/log"; exit 1
    fi
    require_split "$work/log"
    grep -q "\[jit-cache\] $trace " "$work/log"
    grep -q 'the next reload applies: ok' "$work/result"
done
edits=4
if [[ ${3:-} == --long ]]; then edits=50; fi
sed "s/i < 50/i < $edits/;s/result == 67/result == $((edits+17))/" tests/cases/live-runtime/worker.ab.in >"$work/worker.ab"
"$compiler" run --fast --offline "$work/worker.ab" -- "$work/worker.ab" >"$work/result" 2>"$work/log" ||
    { tail -n 10 "$work/result" "$work/log"; exit 1; }
require_split "$work/log"
grep -q "worker $((edits+17)) drops 1" "$work/result"
}

# The same unit and fallback checks cover both first-generation paths.
parts_flag=
if [[ ${2:-} != --balanced ]]; then
    parts_flag=--fast
    test_split_runtime "$@"
fi
# A static run miss large enough to exercise separate objects. The HTTP code
# must be reachable but never actually bind a socket. getpid also exists in
# the host, whose positive answer would break both initializers.
{
    echo 'import "abla/process"'
    echo 'import "abla/io"'
    sed -n "1,/^}/p" tests/cases/thread-local-image/main.ab
    sed 's/fun main: int/fun serve: int/' examples/event-http-server.ab
    cat <<'AB'
extern:"c" fun getpid(): i32
@export("getpid")
fun localPid(): i32 = -13
fun mark(x: int): int {
    println(x)
    x
}
val first = mark(tick() - 5 - int(getpid()))
val second = mark(first + tick() + 5)
fun leaf(x: int): int {
    if (x == 24) panic("expected")
    0
}
fun relay(x: int): int = leaf(x)
fun main: int = if (processArgumentCount() == 999) serve() else relay(second)
AB
} >"$work/parts.ab"
site=$(grep -n 'panic("expected")' "$work/parts.ab" | cut -d: -f1)
cores=$(nproc || echo 1)
free_kib=$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)
for units in 1 4; do
    for trace in stored hit; do
        status=0
        ABLA_CODEGEN_UNITS=$units ABLA_CODEGEN_JOBS=$units ABLA_CODEGEN_UNITS_TRACE=1 \
            ABLA_CACHE_DIR="$work/parts-$units" "$compiler" run ${parts_flag:+"$parts_flag"} --offline "$work/parts.ab" \
            >"$work/result" 2>"$work/log" || status=$?
        if [[ $status != 101 || $(cat "$work/result") != $'13\n24' ]]; then
            cat "$work/result" "$work/log" >&2
            exit 1
        fi
        if [[ $parts_flag ]]; then require_split "$work/log"; fi
        grep -Fq "[jit-cache] $trace " "$work/log"
        grep -Fxq 'panic: expected' "$work/log"
        grep -F "parts.ab:$site:" "$work/log" >"$work/site"
        if [[ $units == 4 && $trace == stored ]] && ((cores >= 2 && free_kib >= 262144)); then
            grep -q '[234] units and the data.*(native-run)' "$work/log"
        elif grep -q '(native-run)' "$work/log"; then
            exit 1
        fi
        if [[ $units == 1 ]]; then cp "$work/site" "$work/baseline"; else cmp "$work/baseline" "$work/site"; fi
    done
done
# The compiler still owns a usable module until the joined object is complete.
# A worker failure must look like an ordinary serial run, including TLS, the
# program's own getpid and the application panic. No trace in normal stderr.
if ((cores >= 2 && free_kib >= 262144)); then
    (
        unset ABLA_JIT_CACHE_TRACE ABLA_LIVE_TRACE ABLA_CODEGEN_UNITS_TRACE
        export ABLA_CODEGEN_UNITS=2 ABLA_CODEGEN_JOBS=2
        check_fallback() {
            local status=$1
            if [[ $status != 101 ]] || ! cmp "$work/result" "$work/fallback.out" ||
                ! cmp "$work/expected.err" "$work/fallback.err"; then
                cat "$work/fallback.out" "$work/fallback.err" >&2
                exit 1
            fi
            [[ -z $(find "$ABLA_CACHE_DIR/run-scratch" -mindepth 1 -print -quit) ]]
        }
        { echo 'panic: expected'; cat "$work/baseline"; } >"$work/expected.err"
        export ABLA_CACHE_DIR="$work/killed"
        "$compiler" run ${parts_flag:+"$parts_flag"} --offline "$work/parts.ab" >"$work/fallback.out" 2>"$work/fallback.err" &
        parent=$!
        killed=
        while [[ -r /proc/$parent/task/$parent/children && ! $killed ]]; do
            for child in $(cat "/proc/$parent/task/$parent/children" 2>/dev/null); do
                if grep -qa -- --codegen-unit "/proc/$child/cmdline" 2>/dev/null && kill -KILL "$child"; then
                    killed=$child
                    break
                fi
            done
            sleep .01
        done
        status=0
        wait "$parent" || status=$?
        [[ $killed && ! -d /proc/$killed ]]
        check_fallback "$status"

        # Locate writes and forks from this invocation, without depending on
        # how many the driver performs before reaching the run plan.
        if command -v strace >/dev/null && strace -qq -o /dev/null true 2>/dev/null; then
            export ABLA_CACHE_DIR="$work/count"
            status=0
            strace -qq -y -e trace=fork,write -o "$work/calls" -- "$compiler" run ${parts_flag:+"$parts_flag"} --offline "$work/parts.ab" \
                >"$work/fallback.out" 2>"$work/fallback.err" || status=$?
            check_fallback "$status"
            bitcode=$(awk '/^write\(/ {n++} /^write\(.*joined.o.units.bc>/ {print n;exit}' "$work/calls")
            worker=$(awk '/^fork\(/ {n++} /^write\(.*joined.o.units.plan>/ {print n+1;exit}' "$work/calls")
            [[ $bitcode && $worker ]]
            for injection in "write:error=ENOSPC:when=$bitcode" "fork:error=EAGAIN:when=$worker"; do
                export ABLA_CACHE_DIR="$work/$injection"
                status=0
                strace -qq -e trace=write,fork -e "inject=$injection" -o "$work/injected" -- \
                    "$compiler" run ${parts_flag:+"$parts_flag"} --offline "$work/parts.ab" >"$work/fallback.out" 2>"$work/fallback.err" || status=$?
                grep -q INJECTED "$work/injected"
                check_fallback "$status"
            done
        fi
    )
fi
if [[ $parts_flag ]]; then
    echo "live runtime: startup, fallback, restart, rollback and $edits edits with a worker passed"
    exit 0
fi

# The explicit live path must still use LLJIT directly, even on a miss.
status=0
ABLA_CODEGEN_UNITS_TRACE=1 ABLA_CACHE_DIR="$work/explicit" \
    "$compiler" run --live --offline "$work/parts.ab" >"$work/result" 2>"$work/log" || status=$?
[[ $status == 101 && $(cat "$work/result") == $'13\n24' ]]
if grep -q '(native-run)' "$work/log"; then exit 1; fi

# Default run remains live. Keep a callback and a mutated global across
# the first edit. Only the original generation may have worker objects.
{
    echo 'import "abla/live"'
    echo 'import "abla/text"'
    echo 'import "abla/io"'
    echo 'import "abla/sys/linux/fs"'
    echo 'import "abla/sys/linux/process"'
    sed 's/fun main: int/fun serve: int/' examples/event-http-server.ab
    cat <<'AB'
var saved = 1
fun answer(): int = saved + 2
fun main: int {
    if (linuxArgumentCount() == 999) return serve()
    saved = 40
    val before: () -> int = answer
    if (!liveAvailable() || before() != 42) return 1
    val source = Path(linuxArgument(linuxArgumentCount() - 1))
    if (!source.writeText(source.readText().replace("saved + " + "2", "saved + 3"))) return 2
    if (!liveReload().applied()) return 3
    if (saved != 40 || before() != 43 || answer() != 43) return 4
    println("reloaded")
    0
}
AB
} >"$work/edit.ab"
ABLA_CODEGEN_UNITS=4 ABLA_CODEGEN_JOBS=4 ABLA_CODEGEN_UNITS_TRACE=1 \
    "$compiler" run --offline "$work/edit.ab" -- "$work/edit.ab" >"$work/result" 2>"$work/log" ||
    { cat "$work/result" "$work/log" >&2; exit 1; }
[[ $(cat "$work/result") == reloaded ]]
if ((cores >= 2 && free_kib >= 262144)); then
    [[ $(grep -c '(native-run)' "$work/log") == 1 ]]
fi
echo "balanced run: initializers, TLS, cache, failure cleanup, panic site and reload passed"

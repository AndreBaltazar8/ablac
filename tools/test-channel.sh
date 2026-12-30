#!/usr/bin/env bash
# abla/channel's Channel<T>: order, closing and cancelling, many threads under collection, and what the compiler refuses.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { echo "channel: $*" >&2; exit 1; }

"$compiler" build "$root/tests/cases/channel/behaviour.ab" -o "$work/behaviour"
"$root/tools/run-limited.sh" "$work/behaviour" >"$work/out" || fail "behaviour exited with $?"
cmp "$root/tests/cases/channel/behaviour.expected" "$work/out" || fail 'behaviour printed something else'

# Use at most two of the CPUs the runner was given, even for disjoint masks.
"$compiler" build "$root/tests/cases/channel/backoff.ab" -o "$work/backoff"
affinity=()
if [[ $(uname -s) == Linux ]] && command -v taskset >/dev/null; then
    cpus=$(awk '/^Cpus_allowed_list:/ {
        split($2, groups, ",")
        split(groups[1], first, "-")
        printf "%d", first[1]
        if (first[2] > first[1]) printf ",%d", first[1] + 1
        else if (groups[2]) printf ",%d", groups[2]
    }' /proc/self/status)
    affinity=(taskset -c "$cpus")
fi
for run in 1 2 3; do
    ABLA_MAX_SECONDS=10 "$root/tools/run-limited.sh" ${affinity[@]+"${affinity[@]}"} "$work/backoff"
done
ABLA_GC_STRESS=1 ABLA_MAX_SECONDS=20 "$root/tools/run-limited.sh" ${affinity[@]+"${affinity[@]}"} "$work/backoff"
if [[ $(uname -m) == x86_64 ]]; then
    "$compiler" --emit-llvm "$root/tests/cases/channel/backoff.ab" >"$work/backoff.ll"
    grep -Fq 'call void @llvm.x86.sse2.pause()' "$work/backoff.ll" || fail 'missing spin hint'
fi


# A channel must preserve order and wake all participants even when collection
# interrupts a handoff. Compile once per example, then vary the runtime only.
for case_name in pool pipeline inbox last waits; do
    base="$root/tests/cases/channel/$case_name"
    "$compiler" build "$base.ab" -o "$work/$case_name"
    for run in 1 2 3; do
        for mode in native stress; do
            if [[ $mode == stress ]]; then
                ABLA_GC_STRESS=1 "$root/tools/run-limited.sh" "$work/$case_name" >"$work/out"
            else
                "$root/tools/run-limited.sh" "$work/$case_name" >"$work/out"
            fi
            cmp "$base.expected" "$work/out" || fail "$case_name $mode run $run returned the wrong result"
        done
    done
done

# A sender asleep holds a value nothing else names: a collection on another thread must keep it. Capacity 3 lost one in
# about two runs of three before its caller rooted it.
"$compiler" build "$root/tests/cases/channel/stress.ab" -o "$work/stress"
printf '%s\n' '1 199990000 0' '3 199990000 0' '64 199990000 0' 'cancel ok' >"$work/expected"
for run in 1 2 3 4 5 6 7 8; do
    "$root/tools/run-limited.sh" "$work/stress" >"$work/out" || fail "stress run $run exited with $?"
    cmp "$work/expected" "$work/out" || { cat "$work/out" >&2; fail "stress run $run lost or changed a value"; }
done

# panics <message> <body>: the program stops with it. An "A|B" message allows either.
panics() {
    printf 'import "abla/channel"\nimport "abla/process/time"\nfun main {\n    val c = Channel<int>(%s)\n    %s\n}\n' "$2" "$3" >"$work/panic.ab"
    "$compiler" build "$work/panic.ab" -o "$work/panic"
    local status=0
    "$root/tools/run-limited.sh" "$work/panic" >"$work/out" 2>&1 || status=$?
    [[ $status == 101 ]] || fail "expected exit 101, got $status: $3"
    grep -Eq "$1" "$work/out" || { cat "$work/out" >&2; fail "no '$1'"; }
}
panics "a channel's capacity must be at least 1" 0 'c.close()'
panics 'receive can never finish' 1 'c.receive()'
panics 'send can never finish' 1 'for (i in 0 until 2) c.send(i)'
# Every thread waits, and the program stops instead of hanging (Linux, where the threads can be counted). The thread
# that is last to wait or to finish says so. Where any of them can be last, each one's message is right.
if [[ $(uname -s) == Linux ]]; then
    panics 'receive can never finish: the channel is empty and every other thread|the program can never finish: this was the last thread' 1 'val t = thread { c.send(1) }
    while (true) { val x = c.receive() ?? break }
    await t'
    panics 'receive can never finish: the channel is empty and every other thread' 1 'val d = Channel<int>(1)
    val t = thread { val x = c.receive(); d.send(1) }
    val y = d.receive()
    await t'
    panics 'send can never finish: the channel is full and every other thread' 1 'val d = Channel<int>(1)
    val t = thread { for (i in 0 until 3) c.send(i) }
    for (i in 0 until 3) d.send(i)
    await t'
    panics 'send can never finish: the channel is full and every other thread|waiting for a thread that can never finish' 1 'val t = thread { for (i in 0 until 3) c.send(i) }
    await t'
    panics 'waiting for a thread that can never finish|receive can never finish: the channel is empty and every other thread' 1 'val t = thread { val x = c.receive() }
    sleep(50)
    await t'
    panics 'the program can never finish: this was the last thread running|receive can never finish: the channel is empty and no other thread' 1 'val t = thread { sleep(50) }
    val x = c.receive()
    await t'
fi

# refused <sentence> <program>: the build fails with it.
refused() {
    printf 'import "abla/io"\nimport "abla/channel"\n%s\n' "$2" >"$work/refused.ab"
    rm -f "$work/refused"
    if "$compiler" build "$work/refused.ab" -o "$work/refused" >"$work/out" 2>&1; then fail "accepted: $2"; fi
    [[ ! -e $work/refused ]] || fail "wrote a program: $2"
    grep -Fq "$1" "$work/out" || { cat "$work/out" >&2; fail "no '$1'"; }
}
# Common guesses when porting a Go channel loop.
refused 'while (true) { val x = q.receive() ?? break; … }' 'fun main { val q = Channel<int>(1)
for (x in q) println("$x") }'
refused 'Use `receive()` to drain the channel until it returns `null` after closing.' 'fun main { val q = Channel<int>(1)
q.isClosed() }'
refused '`Channel<int>.receive` expects no arguments, but this call supplies 1.' 'fun main { val q = Channel<int>(1)
q.receive(40) }'
refused '`Channel<int>` has no visible field called `capacity`.' 'fun main { val q = Channel<int>(1)
val size = q.capacity }'

refused 'A channel cannot carry `array<int>`: another thread could change it at the same time.' 'fun main { val c = Channel<array<int>>(1)
c.send([1]) }'
refused 'A channel cannot carry `P`: its field `x` is a `var`.' 'class P(var x: int)
fun main { val c = Channel<P>(1)
c.send(P(1)) }'
refused 'its field `xs` is `array<int>`, which another thread could change at the same time' 'class Q(val xs: array<int>)
fun main { val c = Channel<Q>(1)
c.send(Q([1])) }'
refused 'of its field `p`: its field `x` is a `var`' 'class P(var x: int)
class Q(val p: P)
fun main { val c = Channel<Q>(1)
c.send(Q(P(1))) }'
refused 'its extension field `mark` can be assigned' 'class P(val x: int)
var P.mark: int = 0
fun main { val c = Channel<P>(1)
c.send(P(1)) }'
refused 'any class can implement this interface' 'interface I { fun f(): int }
fun main { val c = Channel<I>(1)
c.close() }'
refused 'in `B`, its field `n` is a `var`' 'sealed interface I
class A(val n: int): I
class B(var n: int): I
fun main { val c = Channel<I>(1)
c.send(A(1)) }'
refused 'a function can hold values that change' 'fun main { val c = Channel<() -> int>(1)
c.close() }'
refused 'it owns a resource' 'resource class R(val x: int)
fun main { val c = Channel<R>(1)
c.close() }'
refused 'A channel cannot carry `int?`' 'fun main { val c = Channel<int?>(1)
c.send(1) }'
refused 'A transaction cannot call `send` on a channel' 'fun main { val c = Channel<int>(1)
atomic { c.send(1) } }'
refused 'A transaction cannot call `put`' 'fun put(c: Channel<int>) { c.send(1) }
fun main { val c = Channel<int>(1)
atomic { put(c) } }'
refused 'a channel works only while the program runs' 'fun f(): int { val c = Channel<int>(1)
c.send(4)
c.receive() ?? 0 }
fun main { println("${#f()}") }'
echo 'channel: order, closing, cancelling, threads under collection and refusals passed'

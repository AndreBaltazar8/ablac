#!/usr/bin/env bash
# A JIT panic ends the compiler process. No wrapper process or status
# heuristic, and no advice in a binary that can also run independently.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
out="$PWD/build/run-panic"
rm -rf "$out"
mkdir -p "$out"
cd "$out"
unset ABLA_DEBUG ABLA_TEST_FAST_BUILDS
export ABLA_CACHE_DIR="$out/cache"
cat >"bad index.ab" <<'AB'
fun pick(index: int): int {
    val items = [1]
    items[index]
}
fun main: int = pick(2)
AB
cat >explicit.ab <<'AB'
import "abla/process/exit"
fun main { panic("expected") }
AB
echo 'fun main: int = 101' >ordinary.ab

check() {
    local status=0
    "$@" >out 2>err || status=$?
    [[ $status == 101 && ! -s out ]] || { cat out err; exit 1; }
}
advice() {
    [[ $(grep -c '^help:' err) == 1 && $(wc -l <err) == 5 ]] || { cat err; exit 1; }
    grep -Fx "  ablac build $1 --fast -g -o build/panic-debug" err
    grep -Fx '  build/panic-debug 2> build/panic.log' err
    grep -Fx '  ablac symbolize build/panic-debug build/panic.log' err
}
for mode in --fast --fast --no-live; do
    check "$compiler" run "$mode" 'bad index.ab'
    [[ $(head -1 err) == 'panic: index 2 out of bounds for array of size 1' ]]
    advice "'bad index.ab'"
done
# Execute the checked lines verbatim, including quoting, in a clean
# directory. The debug executable itself panics, so expect status 101.
if command -v llvm-symbolizer >/dev/null || [[ $(uname) == Darwin ]]; then
    mkdir fresh
    cp 'bad index.ab' fresh/
    (
        cd fresh
        [[ ! -e build ]]
        ablac() { "$compiler" "$@"; }
        eval "$(sed -n '3p' ../err)"
        status=0
        eval "$(sed -n '4p' ../err)" || status=$?
        [[ $status == 101 ]]
        eval "$(sed -n '5p' ../err)" >frames
        grep -F 'bad index.ab:3' frames || { cat frames >&2; exit 1; }
    )
fi
check "$compiler" run explicit.ab
[[ $(head -1 err) == 'panic: expected' ]]
printf 'panic: expected\nat explicit.ab:2:12\n' >expected
cmp expected err
check "$compiler" run ordinary.ab
[[ ! -s err ]]
check "$compiler" run --built explicit.ab
printf 'panic: expected\nat explicit.ab:2:12\n' >expected
cmp expected err
# Zero resets the limit. Leave one byte, too little for either a template or a suffix.
cat >limit.ab <<'AB'
import "abla/memory"
import "abla/process/exit"
fun main {
    memorySetLimit(memoryLiveBytes() + 1)
    panic("original message")
}
AB
"$compiler" build limit.ab -o limited
check ./limited
printf 'panic: original message\nat limit.ab:5:5\n' >expected
cmp expected err
# A pipe shared with other writers must see the panic and its site together.
cat >shared.ab <<'AB'
import "abla/channel"
import "abla/sys/linux"
import "abla/process/exit"
fun main {
    val ready = Channel<int>(3)
    val writers: array<Thread<void>> = []
    for (n in 0 until 3) {
        writers.append(thread {
            linuxWriteStandardError("working\n")
            ready.send(n)
            for (i in 0 until 5000) linuxWriteStandardError("working\n")
        })
    }
    for (i in 0 until 3) ready.receive() ?? break
    panic("one record")
}
AB
"$compiler" build shared.ab -o shared
for ((i=0; i<20; i++)); do
    status=0
    ./shared 2>&1 | cat >err || status=$?
    [[ $status == 101 ]]
    awk '/^working$/ { next }
         /^panic: one record$/ { if ((getline) > 0 && $0 == "at shared.ab:15:5") seen++; next }
         { bad++ }
         END { exit bad || seen != 1 }' err || { grep -v '^working$' err; exit 1; }
done
# The caller location belongs to the failing expression, even across a
# thread boundary. Never embed the path from the build host.
cat >packet.ab <<'AB'
import "abla/process/exit"
fun decode(n: int): int {
    if (n == 0) panic("empty packet $n")
    10 / n
}
AB
cat >reader.ab <<'AB'
import "packet.ab"
import "abla/process/arguments"
@export("packetIdentity")
fun packetIdentity(n: int): int = n
fun main: int {
    val n = processArgumentCount()
    val t = thread { decode(n) }
    await t
}
AB
"$compiler" build "$PWD/reader.ab" -o located
check ./located
printf 'panic: empty packet 0\nat packet.ab:3:17\n' >expected
cmp expected err
if grep -aFq "$PWD/packet.ab" located; then exit 1; fi
cat >divide.ab <<'AB'
import "abla/process/arguments"
fun main: int = 1 / processArgumentCount()
AB
"$compiler" build divide.ab -o divide
check ./divide
printf 'panic: division by zero\nat divide.ab:2:17\n' >expected
cmp expected err
for flag in -g --backtrace; do
    "$compiler" build explicit.ab -o traced "$flag"
    check ./traced
    grep -Fxq 'panic: expected' err
    if grep -Fxq 'at explicit.ab:2:12' err; then exit 1; fi
done
"$compiler" build explicit.ab -o built --fast
check ./built
if grep -F 'help:' err; then exit 1; fi
grep -Fx 'panic: expected' err
# The same cached program with and without arguments. Never echo their values.
check "$compiler" run --fast 'bad index.ab' -- 'private value'
grep -Fx '  Repeat your program arguments after build/panic-debug in the second command.' err
if grep -F 'private value' err; then exit 1; fi
check "$compiler" run --fast 'bad index.ab'
advice "'bad index.ab'"
# The same site on a cold run and on an object hit. Compare with the
# executable, and with its first application frame in a debug build.
located() {
    local file=$1 point=$2 flag
    "$compiler" build "$file.ab" -o located
    check ./located
    cp err expected
    grep -Fx "at $file.ab:$point" expected
    check "$compiler" run "$file.ab"
    cmp expected err
    for flag in --fast --fast --no-live; do
        check "$compiler" run "$flag" "$file.ab"
        cmp expected err
    done
    if command -v llvm-symbolizer >/dev/null || [[ $(uname) == Darwin ]]; then
        "$compiler" build "$file.ab" --fast -g -o traced
        check ./traced
        "$compiler" symbolize traced err > frames
        if [[ $(uname) == Darwin ]]; then point=${point%:*}; fi
        grep -F 'First application frame:' frames | grep -F "$file.ab:$point"
    fi
}
cat >panic.ab <<'AB'
import "abla/process/exit"

fun main: int {
    panic("bad order 17")
}
AB
cat >unsigned.ab <<'AB'
fun part(n: int): int {
    int(u8(250) / u8(n))
}

fun main: int {
    part(0)
}
AB
cat >remainder.ab <<'AB'
fun bucket(n: int, size: int): int {
    n % size
}

fun main: int {
    bucket(17, 0)
}
AB
cat >thread-panic.ab <<'AB'
import "abla/process/exit"

fun main: int {
    val worker = thread {
        panic("worker crashed")
        0
    }
    await worker
}
AB
located panic 4:5
located unsigned 2:9
located remainder 2:5
located thread-panic 5:9
located divide 2:17

# Only a leading newline changes, including a change in the width of
# the line number. An active frame keeps its old location.
cat >live.in <<'AB'
import "abla/live"
import "abla/sys/linux/fs"
import "abla/sys/linux/process"
import "abla/process/exit"


fun fail(old: bool): int {
    if (old) change()
    panic("live")
}
fun change() {
    val path = Path(linuxArgument(linuxArgumentCount() - 1))
    val source = path.readText()
    if (!path.writeText("\n" + source)) exit(8)
    if (!liveReload().applied()) exit(9)
}
fun main: int {
    if (!OLD) change()
    fail(OLD)
}
AB
for old in false true; do
    sed "s/OLD/$old/g" live.in >live.ab
    check "$compiler" run --live live.ab -- live.ab
    line=10
    if [[ $old == true ]]; then line=9; fi
    printf 'panic: live\nat live.ab:%s:5\n' "$line" >expected
    cmp expected err
done

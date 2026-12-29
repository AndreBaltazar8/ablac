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
cat >"bad size.ab" <<'AB'
fun pick(index: int): int {
    val size = 0 - index
    filledArray(size, 0).size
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
    check "$compiler" run "$mode" 'bad size.ab'
    [[ $(head -1 err) == 'panic: filledArray with a negative size (-2)' ]]
    advice "'bad size.ab'"
done
# Execute the checked lines verbatim, including quoting, in a clean
# directory. The debug executable itself panics, so expect status 101.
if command -v llvm-symbolizer >/dev/null || [[ $(uname) == Darwin ]]; then
    mkdir fresh
    cp 'bad size.ab' fresh/
    (
        cd fresh
        [[ ! -e build ]]
        ablac() { "$compiler" "$@"; }
        eval "$(sed -n '3p' ../err)"
        status=0
        eval "$(sed -n '4p' ../err)" || status=$?
        [[ $status == 101 ]]
        eval "$(sed -n '5p' ../err)" >frames
        grep -F 'bad size.ab:3' frames || { cat frames >&2; exit 1; }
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
check "$compiler" run --fast 'bad size.ab' -- 'private value'
grep -Fx '  Repeat your program arguments after build/panic-debug in the second command.' err
if grep -F 'private value' err; then exit 1; fi
check "$compiler" run --fast 'bad size.ab'
advice "'bad size.ab'"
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
grep -Fxq 'panic: remainder by zero' expected
located thread-panic 5:9
located divide 2:17
cat >index.ab <<'AB'
fun main: int {
    val a = [4, 5, 6]
    a[3]
}
AB
located index 3:5
cat >negative.ab <<'AB'
fun main: int {
    val a = [4, 5]
    a[-1]
}
AB
located negative 3:5
cat >empty.ab <<'AB'
fun main: int {
    val a: array<int> = []
    a[0]
}
AB
located empty 3:5
cat >write.ab <<'AB'
fun main: int {
    var a = [1]
    a[9] = 4
    a[0]
}
AB
located write 3:5
cat >string-array.ab <<'AB'
fun main: int {
    val a = ["tea", "coffee"]
    a[4].size
}
AB
located string-array 3:5
cat >object-array.ab <<'AB'
class Row(val id: int)

fun main: int {
    val rows = [Row(7)]
    rows[2].id
}
AB
located object-array 5:5
cat >after-clear.ab <<'AB'
fun main: int {
    var a = [4, 5]
    a.clear()
    a[1]
}
AB
located after-clear 4:5
cat >string-index.ab <<'AB'
fun main: int {
    val word = "hello"
    word[6]
}
AB
located string-index 3:5
cat >string-slice.ab <<'AB'
fun main: int {
    val word = "hello"
    word.slice(3, 8).size
}
AB
located string-slice 3:5
cat >thread.ab <<'AB'
fun pick(i: int): int {
    val a = [1, 2]
    a[i]
}

fun main: int {
    val worker = thread { pick(5) }
    await worker
}
AB
located thread 3:5
cat >task.ab <<'AB'
fun pick(i: int): int {
    val a = [1, 2]
    a[i]
}

fun main: int {
    val job = task { pick(5) }
    await job
}
AB
located task 3:5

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
    sed "s/OLD/$old/g; s/panic(\"live\")/[42][1]/" live.in >live.ab
    check "$compiler" run --live live.ab -- live.ab
    printf 'panic: index 1 out of bounds for array of size 1\nat live.ab:%s:5\n' "$line" >expected
    cmp expected err
    sed "s/OLD/$old/g; s/panic(\"live\")/\"abc\".slice(1,7).size/" live.in >live.ab
    check "$compiler" run --live live.ab -- live.ab
    printf 'panic: slice 1..7 out of bounds for string of size 3\nat live.ab:%s:5\n' "$line" >expected
    cmp expected err
done

cat >array-slice.ab <<'AB'
import "abla/array/slice"

fun main: int {
    val a = [1, 2]
    a.slice(1, 5).size
}
AB
located array-slice 5:5
sed 's/slice(1, 5)/slice(3)/' array-slice.ab >default-end.ab
located default-end 5:5
for old in false true; do
    line=10
    if [[ $old == true ]]; then line=9; fi
    sed "5cimport \"abla/array/slice\"
s/OLD/$old/g; s/panic(\"live\")/[42].slice(3).size/" live.in >live.ab
    check "$compiler" run --live live.ab -- live.ab
    printf 'panic: slice 3..1 out of bounds for array of size 1\nat live.ab:%s:5\n' "$line" >expected
    cmp expected err
done

# A failure in a library helper has no known application site.
mkdir -p stdlib
sed 's/fun main/fun invalidSlice/' string-slice.ab >stdlib/inner.ab
printf 'import "stdlib/inner.ab"\nfun main: int = invalidSlice()\n' >outer.ab
check "$compiler" run outer.ab
if grep -q '^at ' err; then exit 1; fi
"$compiler" build outer.ab -o outer
check ./outer
grep -Fxq 'panic: slice 3..8 out of bounds for string of size 5' err
[[ $(wc -l <err) == 1 ]]

# Code run during the build is not the program: it uses nothing of the live
# run's, and what stops it is an error of the build with the compiler alive.
cat >site-fine.ab <<'AB'
fun total(count: int): int {
    val values: array<int> = []
    for (index in 0 until count) values.append(index * 2)
    var sum = 0
    for (index in 0 until count) sum = sum + values[index] / (index + 1)
    sum
}
fun main: int = #total(5)
AB
status=0
ABLA_COMPILE_EVAL=jit "$compiler" run site-fine.ab >out 2>err || status=$?
[[ $status == 4 && ! -s out && ! -s err ]] || { cat out err; exit 1; }
site_stops() { # NAME CODE BODY
    printf 'import "abla/process"\nfun stop(n: int): int {\n    val values = [1, 2, 3]\n    %s\n}\nfun main: int = #stop(0)\n' "$3" >"site-$1.ab"
    local status=0
    ABLA_COMPILE_EVAL=jit "$compiler" run "site-$1.ab" >out 2>err || status=$?
    [[ $status != 0 && $status != 101 ]] && grep -Fq "$2" err && ! grep -q '^at \|JIT session error' err ||
        { echo "a stop in build-time code ($1): status $status" >&2; cat out err; exit 1; }
}
site_stops division 'by zero' '7 / n'
site_stops remainder 'by zero' '7 % n'
site_stops index 'out of bounds' 'values[n + 5]'
site_stops slice 'out of bounds' '"abc".slice(n + 1, n + 9).size'
site_stops panic 'stopped here' 'if (n == 0) panic("stopped here")
    values.size'

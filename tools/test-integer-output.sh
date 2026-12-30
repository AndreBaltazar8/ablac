#!/usr/bin/env bash
# A single dynamic int may go to the stack writer only through abla/io.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
out="$PWD/build/integer-output"
mkdir -p "$out"
cd "$out"
cat >direct.ab <<'AB'
import "abla/io"
var calls = 0
fun next(): int {
    calls += 1
    -9223372036854775808
}
fun pair(n: int) {
    print("$n")
    println("${n}")
}
fun main {
    println("${next()}")
    pair(0)
    pair(-1)
    pair(9223372036854775807)
    println("$calls")
}
AB
cat >direct.want <<'OUT'
-9223372036854775808
00
-1-1
92233720368547758079223372036854775807
1
OUT
cat >alias.ab <<'AB'
import "abla/io" as io
fun println(s: string) { io.println("mine $s") }
fun demo(n: int) {
    println("$n")
    io.println("$n")
    println("own $n")
    io.println("aliased $n")
}
fun main { demo(42) }
AB
printf 'mine 42\n42\nmine own 42\naliased 42\n' >alias.want
cat >other.ab <<'AB'
import "abla/io"
fun custom(text: string) { println("custom $text") }
fun shadow(println: (string) -> void, n: int) { println("$n") }
fun demo(n: int) {
    val f = println
    f("$n")
    f("<$n>")
    shadow(custom, n)
    println("$n ")
    print("total: $n")
}
fun main { demo(17) }
AB
printf '17\n<17>\ncustom 17\n17 \ntotal: 17' >other.want
cat >nullable.ab <<'AB'
import "abla/io"
fun show(n: int?) {
    println("$n")
    println("value: $n")
}
fun main { show(null) }
AB
if "$compiler" --emit-llvm nullable.ab >nullable.ll 2>nullable.err; then
    echo "nullable int went through unchecked" >&2
    exit 1
fi
[[ $(grep -c 'detail: string.interpolation:nullable' nullable.err) == 2 ]]
# Prefix and suffix count together, in bytes. The last three lines have
# either too much fixed text or more than one interpolated expression.
cat >mixed.ab <<'AB'
import "abla/io"
var calls = 0
fun next(): int {
    calls += 1
    -9223372036854775808
}
fun show(n: int) {
    println("total: $n")
    print("$n ms")
    println("é\"\n${n}日")
    println("012345678901234567890123456789012345678901234567890123456789${n}abc")
    println("012345678901234567890123456789012345678901234567890123456789${n}abcd")
    println("012345678901234567890123456789012345678901234567890123456789${n}abcde")
    println("$n $n")
    println("${"value "}$n")
}
fun main {
    println("[${next()}]")
    show(17)
    println("calls: $calls")
}
AB
cat >mixed.want <<'OUT'
[-9223372036854775808]
total: 17
17 msé"
17日
01234567890123456789012345678901234567890123456789012345678917abc
01234567890123456789012345678901234567890123456789012345678917abcd
01234567890123456789012345678901234567890123456789012345678917abcde
17 17
value 17
calls: 1
OUT
cat >zero.ab <<'AB'
import "abla/io"
fun show(n: int) {
    println("x\x00$n")
    println("${n}\x00y")
}
fun main { show(17) }
AB
printf 'x\00017\n17\000y\n' >zero.want
# Force interpolation into a string, bypassing the direct integer writer.
cat >pairs.ab <<'AB'
import "abla/io"
fun show(n: int) {
    val text = "$n"
    println(text)
}
fun main {
    for (n in [-9223372036854775808, -10001, -100, -99, -10, -1, 0, 99, 100, 10001, 9223372036854775807]) show(n)
    for (i in 0 until 100) show(100 + i)
}
AB
printf '%s\n' -9223372036854775808 -10001 -100 -99 -10 -1 0 99 100 10001 9223372036854775807 >pairs.want
for ((i = 100; i < 200; i++)); do echo "$i"; done >>pairs.want
for name in direct alias other mixed zero pairs; do
    "$compiler" --emit-llvm "$name.ab" >"$name.ll"
    # Resolve the source label to the actual emitted symbol, including
    # specialized calling conventions. Count calls, not just definitions.
    expected=0
    if [[ $name == direct ]]; then expected=4; fi
    if [[ $name == alias ]]; then expected=1; fi
    decorated=0
    if [[ $name == alias ]]; then decorated=1; fi
    if [[ $name == other ]]; then decorated=2; fi
    if [[ $name == mixed ]]; then decorated=7; fi
    awk -v expected="$expected" -v decorated="$decorated" '
        NR == FNR {
            if (/^attributes #/ && /"abla.source"="[^"]*__write(Decorated)?DecimalOutput"/)
                attr[$2]=/Decorated/ ? 2 : 1
            next
        }
        /^define / {
            for (a in attr) if (index($0, " " a " {")) {
                split($0, parts, "@"); split(parts[2], symbol, /[(]/); writer[symbol[1]]=attr[a]
            }
        }
        /call .*@/ { split($0, parts, "@"); split(parts[2], symbol, /[(]/); calls[symbol[1]]++ }
        END {
            for (name in writer) count[writer[name]]+=calls[name]
            if (count[1]+0 != expected || count[2]+0 != decorated) {
                print FILENAME, "expected", expected, decorated, "stack writer calls, saw", count[1]+0, count[2]+0
                exit 1
            }
        }
    ' "$name.ll" "$name.ll"
    for mode in release fast; do
        flags=()
        if [[ $mode == fast ]]; then flags=(--fast); fi
        "$compiler" build "$name.ab" "${flags[@]}" -o "$name-$mode"
        "./$name-$mode" >actual
        cmp "$name.want" actual
    done
done
if [[ $(uname -s) == Linux ]] && command -v strace >/dev/null; then
    for mode in release fast; do
        strace -qq -e trace=write -o mixed.trace "./mixed-$mode" >actual
        cmp mixed.want actual
        [[ $(grep -c '^write(1,' mixed.trace) == 10 ]]
        strace -qq -e trace=write -e inject=write:error=EINTR:when=1 -o interrupted.trace "./direct-$mode" >actual
        cmp direct.want actual
        # strace skips the first write. Supply the two bytes it claimed to write.
        printf '%s' '-9' >actual
        strace -qq -e trace=write -e inject=write:retval=2:when=1 -o short.trace "./direct-$mode" >>actual
        cmp direct.want actual
    done
fi

# A # call must still go to the evaluator's output provider. The helper
# itself would require native operations that have no grant here.
cat >staged.ab <<'AB'
import "abla/io" as io
fun value(n: int): int {
    io.print("$n")
    io.println("${n + 1}")
    io.println("total: $n ms")
    n
}
fun main: int = #value(41)
AB
printf '4142\ntotal: 41 ms\n' >staged.want
for tier in interp jit; do
    ABLA_COMPILE_EVAL=$tier "$compiler" build staged.ab --fast --no-cache -o staged >staged.out
    cmp staged.want staged.out
done
echo 'integer output: direct calls, aliases, single evaluation, shadowing and string fallbacks passed'

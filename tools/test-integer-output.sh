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
}
fun main { demo(42) }
AB
printf 'mine 42\n42\n' >alias.want
cat >other.ab <<'AB'
import "abla/io"
fun custom(text: string) { println("custom $text") }
fun shadow(println: (string) -> void, n: int) { println("$n") }
fun demo(n: int) {
    val f = println
    f("$n")
    shadow(custom, n)
    println("$n ")
    print("total: $n")
}
fun main { demo(17) }
AB
printf '17\ncustom 17\n17 \ntotal: 17' >other.want
cat >nullable.ab <<'AB'
import "abla/io"
fun show(n: int?) { println("$n") }
fun main { show(null) }
AB
if "$compiler" --emit-llvm nullable.ab >nullable.ll 2>nullable.err; then
    echo "nullable int went through unchecked" >&2
    exit 1
fi
grep -F 'string.interpolation:nullable' nullable.err >/dev/null
for name in direct alias other; do
    "$compiler" --emit-llvm "$name.ab" >"$name.ll"
    # Resolve the source label to the actual emitted symbol, including
    # specialized calling conventions. Count calls, not just definitions.
    expected=0
    if [[ $name == direct ]]; then expected=4; fi
    if [[ $name == alias ]]; then expected=1; fi
    awk -v expected="$expected" '
        NR == FNR { if (/^attributes #/ && /"abla.source"="[^"]*__writeDecimalOutput"/) attr=$2; next }
        /^define / && attr && index($0, " " attr " {") {
            split($0, parts, "@"); split(parts[2], symbol, /[(]/); writer[symbol[1]]=1
        }
        /call .*@/ { split($0, parts, "@"); split(parts[2], symbol, /[(]/); calls[symbol[1]]++ }
        END {
            for (name in writer) count+=calls[name]
            if (count+0 != expected) {
                print FILENAME, "expected", expected, "stack writer calls, saw", count+0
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
    n
}
fun main: int = #value(41)
AB
printf '4142\n' >staged.want
for tier in interp jit; do
    ABLA_COMPILE_EVAL=$tier "$compiler" build staged.ab --fast --no-cache -o staged >staged.out
    cmp staged.want staged.out
done
echo 'integer output: direct calls, aliases, single evaluation, shadowing and string fallbacks passed'

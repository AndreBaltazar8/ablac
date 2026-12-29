#!/usr/bin/env bash
set -euo pipefail
cc=${1:-build/ablac}
[[ $cc == /* || $cc != */* ]] || cc="$PWD/$cc"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export ABLA_SYSROOT=$(pwd)
unset ABLA_TEST_FAST_BUILDS
cd "$tmp"
cat >main.ab <<'AB'
import "abla/io"
import "abla/float/text"
var calls = 0
fun next(): int { calls += 1; -9 }
fun main {
    print(next())
    println(calls)
    println(true)
    print(false)
    println(u64(42))
    println(i8(-3))
    println(3.125)
    println(f32(0.5))
    val line: (string) -> void = println
    line("text")
}
AB
printf '%s\n' -91 true false42 -3 3.125 0.5 text >want
for mode in release fast; do
    flags=()
    if [[ $mode == fast ]]; then flags+=(--fast); fi
    "$cc" build "${flags[@]}" --no-cache main.ab -o app
    ./app >got
    diff -u want got
    "$cc" run "${flags[@]}" main.ab >got
    diff -u want got
done
if command -v wasmtime >/dev/null; then
    "$cc" build --fast --target wasm32-wasi --no-cache main.ab -o app.wasm
    wasmtime app.wasm >got
    diff -u want got
fi
cat >own.ab <<'AB'
import "abla/io" as io
fun println(value: int) { io.print("own "); io.println(value) }
fun main {
    println(3)
    val print: (int) -> void = println
    print(7)
    io.print(8)
    io.println(true)
}
AB
"$cc" run own.ab >got
printf 'own 3\nown 7\n8true\n' >want
diff -u want got
cat >overload.ab <<'AB'
import "abla/io"
import "abla/text/render"
class Point(val x: int) : Text { fun text(): string = "point" }
fun main {
    println(8)
    print(true)
    println(Point(7))
}
AB
"$cc" run overload.ab >got
printf '8\ntruepoint\n' >want
diff -u want got
cat >original.ab <<'AB'
import "abla/io"
fun println(n: int) { print("own") }
fun main { println(3) }
AB
"$cc" run original.ab >got
printf own >want
diff -u want got
cat >ct.ab <<'AB'
import "abla/io"
fun stage(): int { print(4); println(true); 1 }
val n = #stage()
fun main { println(n) }
AB
for mode in interp jit; do
    ABLA_COMPILE_EVAL=$mode ABLA_COMPILE_EVAL_TRIAL_STEPS=0 "$cc" build --fast --no-cache ct.ab -o ct >got
    printf '4true\n' >want
    diff -u want got
done
for value in '1.25' '[1]' 'n' 'secretU32(u32(1))' 'Thing()'; do
    printf 'import "abla/io"\nclass Thing()\nfun main { val n: int? = null; println(%s) }\n' "$value" >bad.ab
    if "$cc" check bad.ab 2>err; then echo "accepted $value" >&2; exit 1; fi
    grep -q E_SEMANTIC err
    if [[ $value == 1.25 ]]; then grep -q 'abla/float/text' err; fi
done
printf 'fun println(x: string) {}\nfun main { println(5) }\n' >bad.ab
if "$cc" check bad.ab 2>err; then exit 1; fi
grep -q E_SEMANTIC err
echo 'scalar print passed'

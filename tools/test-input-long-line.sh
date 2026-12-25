#!/usr/bin/env bash
# LinuxInput.readLine (tests/cases/input-long-line): a 32 MiB line within 20 s (the analysis service reads each request as one line;
# it took the square of the length, 77 s for 16 MiB), lines that are empty, end in CRLF, or have their CR at the end of one 64 KiB
# read and their LF at the start of the next, and a last line without one.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/build/input-long-line"
mkdir -p "$out"
cd "$root"
"$compiler" build tests/cases/input-long-line/main.ab -o "$out/program" --no-cache > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
{
    printf 'a\n\nbc\r\n'
    # 7 bytes so far: 65528 more and the CR is the last byte of the first 64 KiB read.
    head -c 65528 /dev/zero | tr '\0' x; printf '\r\n'
    head -c 33554432 /dev/zero | tr '\0' y; printf '\n'
    printf 'tail'
} > "$out/input.txt"
status=0
timeout 20 "$out/program" < "$out/input.txt" > "$out/output.txt" 2> "$out/error.txt" || status=$?
[[ $status -ne 124 ]] || { echo "input long line: reading a 32 MiB line took more than 20 s" >&2; exit 1; }
[[ $status -eq 0 ]] || { echo "input long line: status $status" >&2; cat "$out/error.txt" >&2; exit 1; }
expected=$'1 aa\n0 --\n2 bc\n65528 xx\n33554432 yy\n4 tl\nlines 6'
[[ "$(cat "$out/output.txt")" == "$expected" ]] || { echo "input long line: got" >&2; cat "$out/output.txt" >&2; echo "expected" >&2; echo "$expected" >&2; exit 1; }
rm -f "$out/input.txt"
echo "input long line: a 32 MiB line within 20 s, empty, CRLF, a CR at a read's end and a last unterminated line"

# The unbuffered public APIs strip only a line terminator. A CR at EOF,
# between characters, or immediately before CRLF is part of the text.
cat > "$out/lines.ab" <<'AB'
import "abla/io"
fun main: int {
    val first = readInputLine()
    if (!first.available || first.text != "a\rb") return 1
    if (readLine() != "c\rd\r") return 2
    val blank = readInputLine()
    if (!blank.available || blank.text != "") return 3
    val tail = readInputLine()
    if (!tail.available || tail.text != "tail\r") return 4
    if (readInputLine().available || readLine() != "") return 5
    0
}
AB
"$compiler" build "$out/lines.ab" --fast -o "$out/lines"
printf 'a\rb\r\nc\rd\r\r\n\r\ntail\r' | "$out/lines"
# EOF, a failed read and an available blank line are distinct. A child
# inheriting stdin starts exactly after the LF consumed by the parent.
cat >"$out/checked.ab" <<'AB'
import "abla/io"
import "abla/process"
fun main: int {
    val first = readInputLine()
    if (first.errorCode != 0) {
        if (first.available || first.text != "" || first.errorCode != 21) return 1
        println("directory")
        return 0
    }
    val expected = InputLine("hello", true)
    if (expected.errorCode != 0 || expected.copy(text = "x").text != "x") return 2
    if (expected != expected || expected == expected.copy() || expected == InputLine("hello", true)) return 4
    if (!first.available) { println("eof"); return 0 }
    if (first.text != expected.text) return 3
    command("cat").run()
}
AB
"$compiler" build "$out/checked.ab" --fast -o "$out/checked"
[[ $("$out/checked" </dev/null) == eof ]]
[[ $(printf 'hello\nchild\n' | "$out/checked") == child ]]
if [[ $(uname) == Linux ]]; then [[ $("$out/checked" <"$out") == directory ]]; fi

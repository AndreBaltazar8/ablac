#!/usr/bin/env bash
# `ablac symbolize`: the stack a crashed program with debug information printed (here a release build with -g, an
# index out of bounds, 8 of 3, two calls deep) comes back with its frames' functions and file:line, the inlined ones
# included: the runtime's panic and the program's own line. Skipped without llvm-symbolizer (or atos on macOS).
# A --backtrace build answers the same from the <output>.debug (Linux) or <output>.dSYM (macOS) the build wrote beside it.
set -euo pipefail
compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
# A plain panic can already name the source line without a stack.
# This diagnostic needs no external symbolizer.
status=0
hint=$(printf 'panic: missing owner\nat app.ab:4:34\n' | "$compiler" symbolize "$compiler" 2>&1) || status=$?
[[ $status == 1 && $hint == *'no stack'* && $hint == *'at file.ab:line:column'* ]] ||
    { echo "symbolize: missing plain panic guidance ($status): $hint" >&2; exit 1; }
if [[ $(uname -s) == Darwin ]]; then tool=atos; else tool=llvm-symbolizer; fi
if ! command -v "$tool" >/dev/null 2>&1; then
    echo "symbolize: skipped (no $tool)"
    exit 0
fi
out="$project_root/build/symbolize-test"
rm -rf "$out"
mkdir -p "$out"
"$compiler" build "$project_root/tests/cases/symbolize/crash.ab" -o "$out/crash" -g --no-cache
# On macOS the program's debug map names objects the build removes: its DWARF is in crash.dSYM beside it.
if [[ $(uname -s) == Darwin && ! -s $out/crash.dSYM/Contents/Resources/DWARF/crash ]]; then
    echo 'symbolize: a -g build wrote no crash.dSYM' >&2; ls -la "$out" >&2; exit 1
fi
set +e
"$out/crash" > /dev/null 2> "$out/crash.txt"
status=$?
set -e
[[ $status -eq 101 ]] || { echo "symbolize: the probe exited $status" >&2; cat "$out/crash.txt" >&2; exit 1; }
grep -q '^panic: index 8 out of bounds for array of size 3$' "$out/crash.txt" ||
    { echo 'symbolize: the probe did not panic as expected' >&2; cat "$out/crash.txt" >&2; exit 1; }
"$compiler" symbolize "$out/crash" "$out/crash.txt" > "$out/symbolized.txt"
# From standard input too.
"$compiler" symbolize "$out/crash" < "$out/crash.txt" > "$out/symbolized-input.txt"
cmp -s "$out/symbolized.txt" "$out/symbolized-input.txt" ||
    { echo 'symbolize: standard input gave another answer' >&2; exit 1; }
symbolized=$(< "$out/symbolized.txt")
for expected in '#0 ' '__ablaRuntimePanicArrayIndex' 'crash.ab:7'; do
    [[ $symbolized == *"$expected"* ]] ||
        { echo "symbolize: no \"$expected\" in the symbolized stack" >&2; cat "$out/crash.txt" "$out/symbolized.txt" >&2; exit 1; }
done
# A --fast build on x86-64 Linux links the prebuilt runtime, whose DWARF names the standard library under /abla-toolchain/stdlib
# (llvm-symbolizer says so): symbolize names the installed file instead, one that exists.
if [[ $(uname -s) == Linux && $(uname -m) == x86_64 ]]; then
    # Tiny programs can lose the entire runtime .text to section GC.
    # A range relocated to zero then shadows the program in LLVM's reader.
    for op in divide remainder unsigned recursion; do
        case $op in
            divide) expr='42 / n'; arg=0 ;;
            remainder) expr='17 % n'; arg=0 ;;
            unsigned) expr='int(u8(250) / u8(n))'; arg=0 ;;
            recursion) expr='if (n == 0) 0 else n - stepDown(n - 1)'; arg=-1 ;;
        esac
        printf 'fun stepDown(n: int): int {\n    %s\n}\nfun main: int = stepDown(%s) + 1\n' "$expr" "$arg" >"$out/$op.ab"
        "$compiler" build "$out/$op.ab" --fast -g -o "$out/$op"
        status=0
        "$out/$op" >/dev/null 2>"$out/$op.log" || status=$?
        [[ $status == 101 ]] || { echo "$op exited $status" >&2; exit 1; }
        "$compiler" symbolize "$out/$op" "$out/$op.log" >"$out/$op.frames"
        grep -Eq "^First application frame: .*stepDown at .*$op\\.ab:2:" "$out/$op.frames" ||
            { cat "$out/$op.frames" >&2; exit 1; }
        if command -v gdb >/dev/null; then
            gdb -nx -batch "$out/$op" -ex "info line $op.ab:2" >"$out/$op.gdb" 2>&1
            grep -Fq 'stepDown' "$out/$op.gdb" || { cat "$out/$op.gdb" >&2; exit 1; }
        fi
    done
    "$compiler" build "$project_root/tests/cases/symbolize/crash.ab" -o "$out/fast" --fast -g --no-cache
    set +e
    "$out/fast" > /dev/null 2> "$out/fast.txt"
    set -e
    grep -Fq "ablac symbolize <binary> <log>" "$out/fast.txt"
    "$compiler" symbolize "$out/fast" "$out/fast.txt" > "$out/fast-symbolized.txt"
    runtime_frame=$(grep -m 1 -o '[^ ]*/abla/runtime/self/entry\.ab' "$out/fast-symbolized.txt" || true)
    [[ -n $runtime_frame && -f $runtime_frame && $runtime_frame != /abla-toolchain/* ]] ||
        { echo "symbolize: the --fast runtime frame names [$runtime_frame], not the installed file" >&2; cat "$out/fast-symbolized.txt" >&2; exit 1; }
    [[ $(< "$out/fast-symbolized.txt") == *'crash.ab:7'* ]] ||
        { echo 'symbolize: no crash.ab:7 in the --fast stack' >&2; cat "$out/fast-symbolized.txt" >&2; exit 1; }
    grep -aFq '/abla-toolchain/stdlib' "$out/fast" ||
        { echo 'symbolize: the --fast program did not link the prebuilt runtime (no /abla-toolchain/stdlib in its DWARF)' >&2; exit 1; }
fi
# A --backtrace build (ELF) ships without DWARF: its line tables are in <output>.debug beside it, under the same build
# id, which symbolize follows (the program's debug link); without that file the same stack has no file:line.
if [[ $(uname -s) == Linux ]]; then
    "$compiler" build "$project_root/tests/cases/symbolize/crash.ab" -o "$out/release" --backtrace --no-cache
    [[ -s $out/release.debug ]] || { echo 'symbolize: --backtrace wrote no release.debug' >&2; exit 1; }
    ! llvm-readelf -S "$out/release" | grep debug_line > /dev/null ||
        { echo 'symbolize: the --backtrace program kept its DWARF' >&2; exit 1; }
    program_id=$(llvm-readelf -n "$out/release" | grep 'Build ID')
    debug_id=$(llvm-readelf -n "$out/release.debug" 2> /dev/null | grep 'Build ID')
    [[ -n $program_id && $program_id == "$debug_id" ]] ||
        { echo "symbolize: build ids differ: '$program_id' and '$debug_id'" >&2; exit 1; }
    set +e
    "$out/release" > /dev/null 2> "$out/release.txt"
    set -e
    "$compiler" symbolize "$out/release" "$out/release.txt" > "$out/release-symbolized.txt"
    [[ $(< "$out/release-symbolized.txt") == *'crash.ab:7'* ]] ||
        { echo 'symbolize: no crash.ab:7 from release.debug' >&2; cat "$out/release.txt" "$out/release-symbolized.txt" >&2; exit 1; }
    mv "$out/release.debug" "$out/release.moved"
    printf 'fun main: int = 0\n' >"$out/other.ab"
    "$compiler" build "$out/other.ab" -o "$out/other" --backtrace --no-cache
    cp "$out/other.debug" "$out/release.debug"
    "$compiler" symbolize "$out/release" "$out/release.txt" >"$out/mixed" 2>"$out/mixed.err"
    grep -Fq 'different build IDs' "$out/mixed.err"
    rm "$out/release.debug"
    "$compiler" symbolize "$out/release" "$out/release.txt" > "$out/release-without.txt"
    [[ $(< "$out/release-without.txt") != *'crash.ab:7'* ]] ||
        { echo 'symbolize: file:line without release.debug' >&2; exit 1; }
fi
# A --backtrace build (macOS) ships without its debug map: its DWARF is in <output>.dSYM beside it, under the image's
# UUID, which symbolize gives atos; without the bundle the same stack has no file:line.
if [[ $(uname -s) == Darwin ]]; then
    "$compiler" build "$project_root/tests/cases/symbolize/crash.ab" -o "$out/release" --backtrace --no-cache
    dwarf="$out/release.dSYM/Contents/Resources/DWARF/release"
    [[ -s $dwarf ]] || { echo 'symbolize: --backtrace wrote no release.dSYM' >&2; ls -R "$out" >&2; exit 1; }
    ! nm -ap "$out/release" | grep -E ' (OSO|SO) ' > /dev/null ||
        { echo 'symbolize: the --backtrace program kept its debug map' >&2; nm -ap "$out/release" | grep ' OSO ' >&2; exit 1; }
    program_uuid=$(dwarfdump --uuid "$out/release" | awk '{ print $2 }')
    debug_uuid=$(dwarfdump --uuid "$dwarf" | awk '{ print $2 }')
    [[ -n $program_uuid && $program_uuid == "$debug_uuid" ]] ||
        { echo "symbolize: UUIDs differ: '$program_uuid' and '$debug_uuid'" >&2; exit 1; }
    set +e
    "$out/release" > /dev/null 2> "$out/release.txt"
    status=$?
    set -e
    [[ $status -eq 101 ]] || { echo "symbolize: the --backtrace probe exited $status" >&2; cat "$out/release.txt" >&2; exit 1; }
    "$compiler" symbolize "$out/release" "$out/release.txt" > "$out/release-symbolized.txt"
    [[ $(< "$out/release-symbolized.txt") == *'crash.ab:7'* ]] ||
        { echo 'symbolize: no crash.ab:7 from release.dSYM' >&2; cat "$out/release.txt" "$out/release-symbolized.txt" >&2; exit 1; }
    mv "$out/release.dSYM" "$out/release.moved"
    "$compiler" symbolize "$out/release" "$out/release.txt" > "$out/release-without.txt" || true
    [[ $(< "$out/release-without.txt") != *'crash.ab:7'* ]] ||
        { echo 'symbolize: file:line without release.dSYM' >&2; cat "$out/release-without.txt" >&2; exit 1; }
fi
# Source-facing generic methods and generated wrappers at line zero.
cat >"$out/unwrap.ab" <<'AB'
import "abla/result"
class Stock(val amount: int)
fun main: int {
    val result = failed<Stock>("stock.empty", "empty")
    result.unwrap().amount
}
AB
"$compiler" build "$out/unwrap.ab" --fast -g -o "$out/unwrap"
status=0
"$out/unwrap" 2>"$out/unwrap.err" || status=$?
[[ $status == 101 ]]
"$compiler" symbolize "$out/unwrap" "$out/unwrap.err" >"$out/pretty"
grep -F 'Result<Stock>.unwrap' "$out/pretty" >/dev/null || { cat "$out/pretty"; exit 1; }
if grep -E '__abla_generic_|__abla_on_|:0:[0-9]+$|:0\)$' "$out/pretty"; then exit 1; fi
"$compiler" symbolize --raw "$out/unwrap" <"$out/unwrap.err" >"$out/raw"
grep -F 'Result__abla_generic_Stock.unwrap__abla_on_' "$out/raw" >/dev/null
if [[ $(uname) == Linux ]]; then grep ':0:0$' "$out/raw" >/dev/null; fi
# A text with no stack says so.
if printf 'panic: boom\n' | "$compiler" symbolize "$out/crash" > /dev/null 2> "$out/none.err"; then
    echo 'symbolize: a text without a stack was accepted' >&2
    exit 1
fi
grep -q 'no stack' "$out/none.err" || { echo 'symbolize: no reason for a text without a stack' >&2; exit 1; }
grep -F -- '--backtrace for a release build' "$out/none.err" >/dev/null
echo 'symbolize: a crash stack comes back with its functions and file:line, the inlined frames included'
# A fixed symbolizer transcript makes this independent of LLVM's inlining choices.
mkdir "$out/bin"
cat >"$out/bin/llvm-symbolizer" <<'SH'
#!/bin/sh
cat "$FRAMES"
SH
chmod +x "$out/bin/llvm-symbolizer"
export FRAMES="$out/frames"
printf '0x1234\n' >"$out/addresses"
cat >"$FRAMES" <<'END'
__abla_unit.app.dispatch at ./app.ab:0:0
 (inlined by) __abla_unit.app.main at ./app.ab:58:5
 (inlined by) __abla_unit.other.run at ./other.ab:9:1

END
# Use a non-Mach-O input even on a Mac.
replay() {
    PATH="$out/bin:$PATH" ABLA_CODEGEN_INPROCESS=0 "$compiler" symbolize "$@" "$FRAMES" "$out/addresses" >"$out/out" 2>"$out/err"
}
replay
[[ ! -s $out/err ]]
printf 'First application frame: app.main at ./app.ab:58:5\n#0 app.main at ./app.ab:58:5\n    (inlined by) other.run at ./other.ab:9:1\n' | diff -u - "$out/out"
replay --raw
[[ $(head -1 "$out/out") == '#0 __abla_unit.app.dispatch at ./app.ab:0:0' ]]
grep -Fx '#0 __abla_unit.app.dispatch at ./app.ab:0:0' "$out/out"
grep -F '(inlined by) __abla_unit.app.main' "$out/out"
printf 'host.trap at /other/stdlib/abla/runtime/entry.ab:3:1\n (inlined by) app.price at ./app.ab:6:9\n\nmain at ./app.ab:12:8\n' >"$FRAMES"
replay
[[ $(head -1 "$out/out") == 'First application frame: app.price at ./app.ab:6:9' ]]
grep -Fx '#0 host.trap at /other/stdlib/abla/runtime/entry.ab:3:1' "$out/out"
printf 'exit.panic at /other/stdlib/abla/process/exit/entry.ab:30:5\n\napp.main at ./app.ab:0:0\n' >"$FRAMES"
replay
[[ $(grep -c 'no application source line.*exact build.*[.]debug.*--fast -g' "$out/err") == 1 ]]
replay --raw
[[ ! -s $out/err ]]
# The optimizer can inline these down to identical machine call sequences.
# Each failure must retain the source line of its own call.
cat >"$out/pair.ab" <<'AB'
import "abla/result"
import "abla/process"
import "abla/io"
fun load(x: string): Result<int> {
    if (x == "bad") return failed<int>("input", "bad input")
    Ok(1)
}
fun sell(x: int): Result<string> {
    if (x == 1) return failed<string>("sale", "invalid sale")
    Ok("done")
}
fun main {
    val n = load(processArgument(0)).unwrap()
    val text = sell(n).unwrap()
    println(text)
}
AB
cat >"$out/two-index.ab" <<'AB'
import "abla/io"
import "abla/process"

fun pick(words: array<string>, flag: string): string {
    if (flag == "a") return words[words.size]
    words[words.size + 1]
}
fun main {
    val words = processArguments()
    println(pick(words, words[0]))
}
AB
fault_line() {
    local program=$1 input=$2 line=$3 other=$4 status=0
    "$out/$program" "$input" 2>"$out/fault" || status=$?
    [[ $status == 101 ]] || { cat "$out/fault" >&2; exit 1; }
    "$compiler" symbolize "$out/$program" "$out/fault" >"$out/locations"
    if ! grep -E "$program\.ab:$line([^0-9]|$)" "$out/locations" >/dev/null ||
        grep -E "$program\.ab:$other([^0-9]|$)" "$out/locations" >/dev/null; then
        echo "symbolize: expected $program.ab:$line for $input" >&2
        cat "$out/fault" "$out/locations" >&2
        exit 1
    fi
}
for example in pair two-index; do
    "$compiler" build "$out/$example.ab" -g --no-cache -o "$out/$example"
done
fault_line pair bad 13 14
fault_line pair a 14 13
fault_line two-index a 5 6
fault_line two-index bad 6 5
# Check the protection even on targets where instruction selection happens
# to keep the two calls distinct. The attributes belong to the cold callees.
ABLA_KEEP_LLVM_TEXT=1 "$compiler" build "$out/two-index.ab" -g --no-cache -o "$out/protected"
grep -E 'nomerge .*"abla.source"="__ablaRuntimeArrayGetBoxedOther"' "$out/protected.ll" >/dev/null

#!/usr/bin/env bash
# An extern:"c" declaration and an @export of the same symbol in one program are one function to the linker: their
# signatures (parameter count, parameter types, result) must agree, or the build fails naming both places. A match
# (a nominal scalar is its underlying type), an extern with no export, and an export nobody declares stay allowed.
# @exportLocal("name") binds only the program's own declarations: internal, emitted only when called, and an error
# when no extern:"c" declaration names it.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cases=$project_root/tests/cases/extern-export
output_directory=$project_root/build/extern-export
rm -rf "$output_directory"
mkdir -p "$output_directory"
export ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-2048}

# A misspelt kind must not reach lowering, even if nobody calls the function.
for kind in C missing; do
    printf '// declaration\nnoescape extern:"%s" fun score(): int\n' "$kind" >"$output_directory/kind.ab"
    if [[ $kind == C ]]; then
        echo 'trusted fun main: int = score()' >>"$output_directory/kind.ab"
    else
        echo 'fun main {}' >>"$output_directory/kind.ab"
    fi
    for mode in check fast build; do
        args=(build "$output_directory/kind.ab" -o "$output_directory/program")
        if [[ $mode == check ]]; then args=(check "$output_directory/kind.ab"); fi
        if [[ $mode == fast ]]; then args+=(--fast); fi
        log=$output_directory/$kind-$mode.log
        status=0
        "$compiler" "${args[@]}" --offline >"$log" 2>&1 || status=$?
        [[ $status == 1 && $(grep -c '^error\[' "$log") == 1 ]] &&
            grep -Fq 'error[E_LLVM_INSTRUCTION_UNSUPPORTED]: Unknown extern kind. For a C function use `extern:"c"`.' "$log" &&
            grep -Fq "  --> $output_directory/kind.ab:2:" "$log" ||
            { echo "extern-export: $kind $mode"; cat "$log"; exit 1; }
    done
done
runs() { # $1 = case, $2 = exit status
    "$compiler" build "$cases/$1.ab" -o "$output_directory/$1" --no-cache > "$output_directory/$1.err" 2>&1 ||
        { echo "extern-export: $1 didn't build"; cat "$output_directory/$1.err"; exit 1; }
    set +e
    "$output_directory/$1" > "$output_directory/$1.out"
    local status=$?
    set -e
    [[ $status == "$2" ]] || { echo "extern-export: $1 exited $status, not $2"; cat "$output_directory/$1.out"; exit 1; }
}
rejected() { # $1 = case, then the texts its diagnostics must contain
    local name=$1; shift
    if "$compiler" build "$cases/$name.ab" -o "$output_directory/$name" --no-cache > "$output_directory/$name.err" 2>&1; then
        echo "extern-export: $name compiled"; exit 1
    fi
    for text in "$@"; do
        grep -qF -- "$text" "$output_directory/$name.err" ||
            { echo "extern-export: $name lacks '$text'"; cat "$output_directory/$name.err"; exit 1; }
    done
    [[ $(grep -c 'extern.export-mismatch' "$output_directory/$name.err") == 1 ]] ||
        { echo "extern-export: $name should have one mismatch"; cat "$output_directory/$name.err"; exit 1; }
}

runs match 42
grep -qx '10 12 1' "$output_directory/match.out" || { echo "extern-export: match printed:"; cat "$output_directory/match.out"; exit 1; }
runs extern-only 5
runs bool 7
grep -qx "true false true" "$output_directory/bool.out" || { echo "extern-export: bool printed:"; cat "$output_directory/bool.out"; exit 1; }
rejected bad-parameter 'extern.export-mismatch:mockDelay@' ':parameter1:i32:i64:' "$cases/bad-parameter.ab"
rejected bad-count 'extern.export-mismatch:mockDelay@' ':parameters:2:1:' "$cases/bad-count.ab"
rejected bad-result 'extern.export-mismatch:mockDelay@' ':result:i32:i64:' "$cases/bad-result.ab"
# The program's own calls of its exported symbol are direct calls to the function, not calls of the exported alias (so they
# are inlined, and the argument ABI optimized, like any internal call); the C symbol itself is still exported: an alias
# in this program, which calls no C.
"$compiler" --emit-llvm "$cases/match.ab" > "$output_directory/match.ll" 2> "$output_directory/match.ll.err" ||
    { echo "extern-export: match.ab did not emit LLVM"; cat "$output_directory/match.ll.err"; exit 1; }
grep -qE "^@mockDelay = alias" "$output_directory/match.ll" || { echo "extern-export: the exported symbol mockDelay is gone"; exit 1; }
if grep -E "call .*@mockDelay\(" "$output_directory/match.ll" >/dev/null; then
    echo "extern-export: a call still goes through the exported alias @mockDelay"; exit 1
fi
# Such a call runs Abla code: the thread must not count as stopped in C meanwhile.
if grep -B1 -E '%native.result[0-9]* = call i64 @.*\(i64 5\)' "$output_directory/match.ll" | grep 'abla_runtime_native_call_enter' >/dev/null; then
    echo "extern-export: a call of the program's own export is bracketed as a C call"; exit 1
fi
# In a program that calls C, an export and a function whose address C gets take the thread out of native state, unless they and what
# they call only compute with scalars and raw memory.
runs check-in 42
"$compiler" --emit-llvm "$cases/check-in.ab" > "$output_directory/check-in.ll" 2> "$output_directory/check-in.ll.err" ||
    { echo "extern-export: check-in.ab did not emit LLVM"; cat "$output_directory/check-in.ll.err"; exit 1; }
for name in quiet_add quiet_store quiet_flag enters_heap enters_divide enters_through_call; do
    body=$(sed -n "/^define [^@]*@$name(/,/^}/p; /^@$name = alias/p" "$output_directory/check-in.ll")
    [[ -n $body ]] || { echo "extern-export: $name is not exported"; exit 1; }
    entered=no
    if grep 'call .*@abla_runtime_callback_enter' <<< "$body" > /dev/null; then entered=yes; fi
    [[ $entered == yes && $name == enters_* || $entered == no && $name == quiet_* ]] ||
        { echo "extern-export: $name leaves native state: $entered"; echo "$body"; exit 1; }
done
adapters=$(grep -c '^define .*_native_adapter(' "$output_directory/check-in.ll")
entered=$(sed -n '/^define .*_native_adapter(/,/^}/p' "$output_directory/check-in.ll" | grep -c 'call .*@abla_runtime_callback_enter') || :
[[ $adapters == 1 && $entered == 1 ]] ||
    { echo "extern-export: $adapters callback adapters, of which $entered leave native state, not 1 and 1"; exit 1; }
# @exportLocal binds only the program's own extern:"c" declarations: the called one runs and is no global symbol, the
# uncalled one is not in the object at all, a plain @export nobody calls stays global; and an object with the hooks
# local has less code than the same program with them plain @export. A local export no extern names is an error.
runs local 42
grep -qx '42' "$output_directory/local.out" || { echo "extern-export: local printed:"; cat "$output_directory/local.out"; exit 1; }
sed 's/@exportLocal(/@export(/' "$cases/local.ab" > "$output_directory/local-plain.ab"
for variant in "$cases/local.ab" "$output_directory/local-plain.ab"; do
    name=$(basename "$variant" .ab)
    "$compiler" build "$variant" --emit object -o "$output_directory/$name.o" --no-cache > "$output_directory/$name.o.err" 2>&1 ||
        { echo "extern-export: $name didn't build an object"; cat "$output_directory/$name.o.err"; exit 1; }
    llvm-nm "$output_directory/$name.o" > "$output_directory/$name.symbols"
done
symbols=$output_directory/local.symbols
if grep -qE ' [A-Z] localPin$' "$symbols"; then echo "extern-export: the local export localPin is a global symbol"; exit 1; fi
if grep -qE ' localIdle$| idleImplementation' "$symbols"; then echo "extern-export: the uncalled local export localIdle is still in the object"; cat "$symbols"; exit 1; fi
grep -qE ' T plainIdle$' "$symbols" || { echo "extern-export: the plain @export plainIdle is no longer a global symbol"; cat "$symbols"; exit 1; }
grep -qE ' T localIdle$' "$output_directory/local-plain.symbols" ||
    { echo "extern-export: as a plain @export, localIdle should be global"; cat "$output_directory/local-plain.symbols"; exit 1; }
text_size() { llvm-size -A "$1" | awk '$1 ~ /^\.text/ { total += $2 } END { print total + 0 }'; }
local_text=$(text_size "$output_directory/local.o")
plain_text=$(text_size "$output_directory/local-plain.o")
(( local_text < plain_text )) || { echo "extern-export: local .text $local_text is not below the plain exports' $plain_text"; exit 1; }
# A live run (`ablac run`, the default on x86-64 Linux and macOS) binds extern:"c" calls by symbol lookup across the JIT
# session's modules: local exports are kept and global there, so a program whose local definitions call one another,
# reached or not, starts (it used to fail with "Symbols not found").
set +e
"$compiler" run "$cases/live/main.ab" > "$output_directory/live.out" 2>&1
live_status=$?
set -e
[[ $live_status == 42 ]] || { echo "extern-export: the live run exited $live_status, not 42"; cat "$output_directory/live.out"; exit 1; }
if "$compiler" build "$cases/local-unbound.ab" -o "$output_directory/local-unbound" --no-cache > "$output_directory/local-unbound.err" 2>&1; then
    echo "extern-export: local-unbound compiled"; exit 1
fi
grep -qF 'export.local-unbound:nobodyCalls' "$output_directory/local-unbound.err" ||
    { echo "extern-export: local-unbound lacks its error"; cat "$output_directory/local-unbound.err"; exit 1; }
echo "extern export: ok (local exports: .text $local_text bytes, $plain_text as plain @export)"

# One linker symbol can need different argument adapters. In particular,
# the runtime has its own write(int, i64*, int), even for a one-line program.
dups=$project_root/tests/cases/extern-calls
out=$output_directory/calls
mkdir "$out"
export ABLA_CACHE_DIR=$out/cache
for mode in release cold warm; do
    set -- --no-cache
    if [[ $mode != release ]]; then set -- --fast --no-cache; fi
    "$compiler" build "$dups/write.ab" "$@" -o "$out/$mode"
    actual=$("$out/$mode")
    [[ $actual == hello ]]
done
actual=$("$compiler" run --jit "$dups/write.ab")
[[ $actual == hello ]]
for order in main reverse; do
    "$compiler" build "$dups/$order.ab" -o "$out/$order"
    "$out/$order"
    "$compiler" build "$dups/$order.ab" --fast -o "$out/$order-fast"
    "$out/$order-fast"
    "$compiler" run --jit "$dups/$order.ab"
done
for tier in interp jit; do
    ABLA_COMPILE_EVAL_TRACE=1 ABLA_COMPILE_EVAL=$tier "$compiler" build "$dups/stage.ab" --no-cache -o "$out/$tier" 2>"$out/$tier.log" ||
        { cat "$out/$tier.log"; exit 1; }
    "$out/$tier"
    if [[ $tier == jit ]]; then grep -qF "note[ct-jit]: native at" "$out/$tier.log"; fi
done

# Both declarations are in the program, so incompatible prototypes must
# fail at the second declaration even if neither function is ever called.
printf '%s\n' 'import "one.ab" as first' 'import "two.ab" as second' 'fun main {}' >"$out/conflict.ab"
echo 'extern:"c" fun seen(slot: i32): int' >"$out/one.ab"
bad_pair() {
    local signature=$1
    shift
    echo "extern:\"c\" fun $signature" >"$out/two.ab"
    if "$compiler" build "$out/conflict.ab" "$@" -o "$out/bad" >"$out/log" 2>&1; then
        echo "accepted mismatched declaration $signature"; exit 1
    fi
    grep -qF 'extern.conflict:seen' "$out/log"
    grep -qF 'seen(i32): int' "$out/log"
    grep -qF 'two.ab:1:1' "$out/log"
    grep -qF 'one.ab:1:1' "$out/log"
}
for signature in 'seen(slot: int): i32' 'seen(slot: i32): void'; do
    echo "extern:\"c\" fun $signature" >"$out/two.ab"
    "$compiler" build "$out/conflict.ab" -o "$out/compatible"
    bad_pair "$signature" --target wasm32-wasi
done
bad_pair 'seen(slot: f32): int'
bad_pair 'seen(slot: cstring): int'
bad_pair 'seen(): int'
bad_pair 'seen(slot: i32): f64'
bad_pair 'seen(slot: int): int' --target wasm32-wasi
# Even when the first declaration ignores the result, check the next two.
printf '%s\n' 'import "ignored.ab" as ignored' 'import "one.ab" as first' 'import "two.ab" as second' 'fun main {}' >"$out/conflict.ab"
echo 'extern:"c" fun seen(slot: int): void' >"$out/ignored.ab"
bad_pair 'seen(slot: i32): f64'
for result in i32 int void; do
    printf '%s\n' "extern:\"c\" fun strlen(text: cstring): $result" \
        "fun measure(): $result { strlen(\"abc\") }" >"$out/$result.ab"
done
cat >"$out/widths.ab" <<'AB'
import "void.ab" as ignored
import "i32.ab" as narrow
import "int.ab" as wide
fun main: int {
    ignored.measure()
    if (narrow.measure() == 3 && wide.measure() == 3) 0 else 1
}
AB
"$compiler" build "$out/widths.ab" -o "$out/widths"
"$out/widths"
echo 'extern calls: distinct adapters and incompatible prototypes'

# No call is necessary to diagnose a cstring result.
reject() {
    if "$compiler" --emit-llvm "$out/help.ab" >"$out/log" 2>&1; then
        echo 'accepted an invalid C boundary'; exit 1
    fi
    grep -qF "$1" "$out/log" || { cat "$out/log"; exit 1; }
}
printf '%s\n' 'extern:"c" fun sqlite3_libversion(): cstring' 'fun main {}' >"$out/help.ab"
reject 'extern.cstring-result:sqlite3_libversion'
grep -qF 'help.ab:1:1' "$out/log"
grep -qF 'nativeCString' "$out/log"
# Nor any other type no C call carries, in a result or a parameter, called or not: one error for each declaration, with what to write.
cat >"$out/help.ab" <<'AB'
type Handle = int
enum Level { Low, High }
class Box(val n: int)
extern:"c" fun a(): int?
extern:"c" fun b(x: int, y: string): void
extern:"c" fun c(): string
extern:"c" fun d(x: i64*?): void
extern:"c" fun e(x: array<u8>, y: any): int
extern:"c" fun f(x: (int) -> int): void
extern:"c" fun g(x: Box): void
extern:"c" fun h(): never
extern:"c" fun i(x: bool?): void
extern:"c" fun ok(a: i8, b: u16, c: u32, d: u64, e: f32, f: f64, g: bool, h: char, i: Handle, j: Level, k: u8*, l: cstring, m: string*): Handle
extern:"c" fun ok2(): Level
extern:"c" fun j(x: int)
extern:"c" fun k(x: Nope)
fun main {}
AB
reject 'extern.type:a:'
while IFS='|' read -r line sentence help; do
    grep -qF "$sentence" "$out/log" && grep -qF "help.ab:$line:1" "$out/log" && grep -qF "$help" "$out/log" ||
        { cat "$out/log"; echo "extern calls: line $line of the unsupported types"; exit 1; }
done <<'AB'
4|C function `a` cannot return `int?`.|Return an `int` status
5|C function `b` cannot take `string`.|Write `cstring`
6|C function `c` cannot return `string`.|nativeCString
7|C function `d` cannot take `int*?`.|a pointer can be null already
8|C function `e` cannot take `array<u8>`.|a pointer to the elements and their count
9|C function `f` cannot take `(int) -> int`.|the address of an exported function
10|C function `g` cannot take `Box`.|handle
11|C function `h` cannot return `never`.|Write `void`
12|C function `i` cannot take `bool?`.|whether there is one
15|C function `j` needs a result type.|or `void`
AB
[[ $(grep -c '^error\[' "$out/log") == 11 ]] || { cat "$out/log"; echo 'extern calls: a supported type was refused, or a declaration twice'; exit 1; }
printf '%s\n' 'import "abla/unsafe/memory"' 'trusted fun main { val cell = nativePointerCell() }' >"$out/help.ab"
reject 'nativePointerCell(nativeNullPointer())'
grep -qF 'value: i64*' "$out/log"
cat >"$out/slot.ab" <<'AB'
import "abla/unsafe/memory"
import "abla/unsafe/memory/raw"
trusted fun main: int {
    val cell = nativePointerCell(nativeNullPointer())
    if (pointerIsNull(cell.load())) 0 else 1
}
AB
"$compiler" build "$out/slot.ab" -o "$out/slot"
"$out/slot"
printf '%s\n' 'fun nativePointerCell(value: int): int = value' 'fun main: int = nativePointerCell()' >"$out/help.ab"
reject 'error[E_SEMANTIC]'
if grep -qF 'nativeNullPointer' "$out/log"; then exit 1; fi
printf '%s\n' '@export("receive")' 'trusted fun receive(ctx: i64*): i32 = 0' 'fun main {}' >"$out/help.ab"
reject 'packages.md#call-sqlite-and-receive-a-row'

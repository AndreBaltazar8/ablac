#!/usr/bin/env bash
# A type a signature writes that nothing declares (`class S(val t: Nope<int>)`, `fun f(x: Nope): int`) is `type.unknown:<name>` at its
# declaration, also when nothing uses it, and once for the name however many places write it. tests/cases/unknown-type/ok-known-types.ab
# builds and runs: every kind of type the language has is known.
set -euo pipefail
compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
case "$compiler" in /*) ;; */*) compiler="$project_root/$compiler" ;; esac
output_directory="$project_root/build/unknown-type"
mkdir -p "$output_directory"

# fixture:the name it is rejected by
fixtures=(field:Nope method-parameter:Nope method-result:Nope function-parameter:Nope function-result:Nope global:Nope interface-member:Nope one-error:Nope
    type-argument:Nope extension-receiver:Strng number-result:1e999)
for entry in "${fixtures[@]}"; do
    fixture=${entry%%:*}
    name=${entry#*:}
    output="$output_directory/$fixture"
    rm -f "$output"
    set +e
    "$compiler" build "$project_root/tests/cases/unknown-type/$fixture.ab" -o "$output" >"$output.out" 2>"$output.err"
    status=$?
    set -e
    if [[ $status -ne 1 ]] || ! grep -Fq "type.unknown:$name" "$output.err"; then
        echo "unknown type: $fixture was not rejected with type.unknown:$name" >&2
        sed -n '1,30p' "$output.err" >&2
        exit 1
    fi
    # (A global's value meets its unknown type too: that one is a second error.)
    [[ $fixture == global ]] || [[ $(grep -c '^error\[' "$output.err") == 1 ]] ||
        { echo "unknown type: $fixture did not report one error" >&2; cat "$output.err" >&2; exit 1; }
    [[ ! -e $output ]] || exit 1
done
# A `:` with no type after it names what it was written for.
for entry in missing-parameter:x missing-result:alarm; do
    fixture=${entry%%:*}
    if "$compiler" build "$project_root/tests/cases/unknown-type/$fixture.ab" -o "$output_directory/$fixture" >"$output_directory/$fixture.err" 2>&1 ||
        [[ $(grep -c '^error\[' "$output_directory/$fixture.err") != 1 ]] ||
        [[ $(grep '^detail:' "$output_directory/$fixture.err") != "detail: type.missing:${entry#*:}" ]]; then
        echo "unknown type: $fixture was not rejected with type.missing:${entry#*:} alone" >&2
        sed -n '1,30p' "$output_directory/$fixture.err" >&2
        exit 1
    fi
done
# Report each empty annotation at its colon, including calls and explicit
# returns in the recovery path. The independent result error must remain.
cat > "$output_directory/empty.ab" <<'AB'
fun half(
    x  :
): int = 1
val count: = 3
fun square(x: int): = x * x
fun bad(): int = "wrong"
class Box(val x: ) {
    fun size(): { return 1 }
}
fun main: int = half(1)
AB
log="$output_directory/empty.err"
if "$compiler" --emit-llvm "$output_directory/empty.ab" >/dev/null 2>"$log"; then exit 1; fi
for place in 2:8 4:10 5:19 7:16 8:15; do
    grep -qFx "  --> $output_directory/empty.ab:$place" "$log" || { cat "$log" >&2; exit 1; }
done
[[ $(grep -c '^detail: type.missing:' "$log") == 5 && $(grep -c '^error\[' "$log") == 6 ]] &&
    grep -qF 'function.result:bad:i64:string' "$log" || { cat "$log" >&2; exit 1; }
sed -e '2s/:/: int/' -e '4,5s/: =/: int =/' -e '6s/"wrong"/1/' -e '7s/: )/: int)/' -e '8s/: {/: int {/' \
    "$output_directory/empty.ab" > "$output_directory/filled.ab"
"$compiler" --emit-llvm "$output_directory/filled.ab" >/dev/null

# Punctuation where a type goes, or inside one, is refused at the token: once for each type, in every place that takes a type.
cat > "$output_directory/punctuation.ab" <<'AB'
extern:"c" fun a(): `
extern:"c" fun b(x: @): int
fun c(x: +): int = 0
fun d(): array<`> { return [] }
class E(val x: [int])
interface F { fun f(x: int`): int }
fun g(x: (int) -> ): int = 0
fun h(x: int[]): int = 0
fun i(x: ?int): int = 0
extern:"c" fun j(): .
class K: int & int
fun l(x: (`) -> int, y: string): int = 0
fun m(x: Map<string, *>): int = 0
extern:"c" fun n(x: (int, string,) -> int, y: array<array<int?>>, z: i64*): i64*
fun main: int = 0
AB
log="$output_directory/punctuation.err"
if "$compiler" --emit-llvm "$output_directory/punctuation.ab" >/dev/null 2>"$log"; then
    echo 'unknown type: punctuation was accepted as a type' >&2
    exit 1
fi
for place in 1:21 2:21 3:10 4:16 5:16 6:27 7:19 8:13 9:10 10:21 11:14 12:11 13:22; do
    grep -qFx "  --> $output_directory/punctuation.ab:$place" "$log" ||
        { echo "unknown type: no error at $place" >&2; cat "$log" >&2; exit 1; }
done
[[ $(grep -c '^error\[E_PARSE_TYPE\]' "$log") == 13 && $(grep -c '^error\[' "$log") == 13 ]] ||
    { echo 'unknown type: punctuation did not report one error for each type' >&2; cat "$log" >&2; exit 1; }

# A `<>` with nothing in it names no type, wherever a type is written: a signature, a field, a variable, a call or a lambda.
cat > "$output_directory/empty-arguments.ab" <<'AB'
fun a(x: array<>): int = 0
class B(val x: Map<>)
fun c(x: array<array<>>): array<> = []
fun main: int {
    val d: array<> = [1]
    val e = array<>()
    val f = { x: array<> -> 0 }
    0
}
AB
log="$output_directory/empty-arguments.err"
if "$compiler" --emit-llvm "$output_directory/empty-arguments.ab" >/dev/null 2>"$log"; then
    echo 'unknown type: an empty <> was accepted' >&2
    exit 1
fi
for place in 1:16 2:20 3:22 3:33 5:18 6:19 7:24; do
    grep -qFx "  --> $output_directory/empty-arguments.ab:$place" "$log" ||
        { echo "unknown type: no error for the empty <> at $place" >&2; cat "$log" >&2; exit 1; }
done
[[ $(grep -c '^error\[E_PARSE_TYPE\]: Expected a type between' "$log") == 7 && $(grep -c '^error\[' "$log") == 7 ]] ||
    { echo 'unknown type: not one error for each empty <>' >&2; cat "$log" >&2; exit 1; }

output="$output_directory/ok-known-types"
"$compiler" build "$project_root/tests/cases/unknown-type/ok-known-types.ab" -o "$output" >"$output.out" 2>"$output.err" ||
    { echo "unknown type: ok-known-types did not build" >&2; cat "$output.err" >&2; exit 1; }
[[ $("$output") == "4" ]] || { echo "unknown type: ok-known-types printed something else" >&2; exit 1; }
"$compiler" build "$project_root/tests/cases/unknown-type/ok-spelled-types.ab" -o "$output_directory/ok-spelled-types" >"$output_directory/spelled.out" 2>"$output_directory/spelled.err" ||
    { echo "unknown type: ok-spelled-types did not build" >&2; cat "$output_directory/spelled.err" >&2; exit 1; }
# A lambda's parameter types are judged as a function's are, called or not: a name nothing declares once, punctuation at its place.
cat > "$output_directory/lambdas.ab" <<'ABLA'
fun main: int {
    val a = { x: strng -> 0 }
    val b = { x: strng, y: int -> y }
    val c = { x: array<Nope> -> 0 }
    val d = { x: String -> 0 }
    0
}
ABLA
if "$compiler" --emit-llvm "$output_directory/lambdas.ab" > /dev/null 2> "$output_directory/lambdas.err"; then
    echo "unknown type: undeclared lambda parameter types built" >&2; exit 1
fi
for place in 2:18 4:24 5:18; do
    grep -Fq "lambdas.ab:$place" "$output_directory/lambdas.err" || { echo "unknown type: no lambda error at $place" >&2; cat "$output_directory/lambdas.err" >&2; exit 1; }
done
[[ $(grep -c '^error\[' "$output_directory/lambdas.err") == 3 ]] || { echo "unknown type: not one error a lambda type" >&2; cat "$output_directory/lambdas.err" >&2; exit 1; }
printf '%s\n' 'fun main: int {' '    val a = { x: + -> 0 }' '    val b = { x: -> 0 }' '    val c = { x: int, yy: array<int>, z: int[] -> 0 }' '    0' '}' > "$output_directory/lambda-marks.ab"
if "$compiler" --emit-llvm "$output_directory/lambda-marks.ab" > /dev/null 2> "$output_directory/lambda-marks.err"; then
    echo "unknown type: punctuation as a lambda parameter's type built" >&2; exit 1
fi
for place in 2:18 3:18 4:45; do
    grep -A2 'E_PARSE_TYPE' "$output_directory/lambda-marks.err" | grep -F "lambda-marks.ab:$place" > /dev/null ||
        { echo "unknown type: no lambda error at $place" >&2; cat "$output_directory/lambda-marks.err" >&2; exit 1; }
done
cat > "$output_directory/lambda-types.ab" <<'ABLA'
class Counter(var n: int)
class Pair<A, B>(val a: A, val b: B)
interface Shape { fun area(): int }
type Id = int
val idle = { x: Id -> 0 }
fun <T, R> apply(value: T, f: (T) -> R): R = f(value)
fun <T> twice(value: T, f: (T) -> T): T {
    val g = { x: T -> f(f(x)) }
    g(value)
}
fun <A, B> firsts(items: array<Pair<A, B>>): int {
    val h = { p: Pair<A, B> -> 1 }
    h(items[0])
}
class Box<T>(val value: T) {
    fun same(): T { val k = { x: T -> x }; k(this.value) }
}
fun main: int {
    val a = { x: int? -> x ?? 1 }
    val b = { m: Map<string, array<int>>, n: f64 -> m.size }
    val c = { var c: Counter -> c.n = 5 }
    val d = { f: ((int) -> int), x: int -> f(x) }
    val e = { p: Pair<int, string> -> p.a }
    val s = { q: Shape? -> 0 }
    var held = Counter(0)
    c(held)
    val m: Map<string, array<int>> = Map()
    a(null) + b(m, 1.0) + d({ y: int -> y + 1 }, 2) + e(Pair(3, "x")) + s(null) +
        twice(4, { x: int -> x * 2 }) + firsts([Pair(1, true)]) + apply("abc", { t: string -> t.size }) + Box(9).same()
}
ABLA
"$compiler" --emit-llvm "$output_directory/lambda-types.ab" > /dev/null 2> "$output_directory/lambda-types.err" || {
    echo "unknown type: declared lambda parameter types refused" >&2; cat "$output_directory/lambda-types.err" >&2; exit 1; }
echo "unknown type: ${#fixtures[@]} refused signatures rejected once each, the known types build"

# Renaming a class leaves bad annotations, not immutable fields or bad loans.
cat > "$output_directory/rename.ab" <<'ABLA'
class Lobby(var count: int)
fun dec(var r: Room) {
    val name = r.names.get(1) ?? return
    r.count -= 1
    val line = "left $name"
}
fun show(r: Room) { for (key in r.names.keys()) {} }
fun main { var room = Lobby(0); dec(room); show(room) }
ABLA
check_rename() {
    if "$compiler" "$@" check "$output_directory/rename.ab" >"$output_directory/rename.log" 2>&1; then
        echo 'rename unexpectedly accepted' >&2; exit 1
    fi
    grep -Fq 'type.unknown:Room' "$output_directory/rename.log"
}
check_rename
grep -Fq 'appears 2 times' "$output_directory/rename.log"
[[ $(grep -c '^error\[' "$output_directory/rename.log") == 1 ]]
check_rename --diagnostic-format=legacy
for code in ownership.mutable-borrow-type:dec member.assign:Room.count member.immutable:Room.count string.interpolation:never for.source; do
    grep -Fq "]: $code" "$output_directory/rename.log"
done
echo 'fun unrelated(r: Lobby) { val x = r.absent }' >> "$output_directory/rename.ab"
check_rename
grep -Fq 'member:Lobby.absent' "$output_directory/rename.log"

# Check the RHS even when the owner of the field is unknown.
cat > "$output_directory/rename.ab" <<'ABLA'
class Lobby(var n: int)
class Held(val room: Room)
fun revive(): Room = Lobby(0)
fun change(var r: Room) {
    r.missing = missing()
    val x: Lobby = r
    val y = Held(Lobby(0))
}
fun main {}
ABLA
check_rename
[[ $(grep -c '^error\[' "$output_directory/rename.log") == 2 ]]
grep -Fq 'call.target:missing' "$output_directory/rename.log"

# A genuine never expression still needs a sentence, not the record key.
cat > "$output_directory/never.ab" <<'ABLA'
import "abla/process/exit"
fun stop(): never = panic("stop")
fun main { val line = "left ${stop()}" }
ABLA
if "$compiler" check "$output_directory/never.ab" >"$output_directory/never.log" 2>&1; then exit 1; fi
grep -Fq 'detail: string.interpolation:never' "$output_directory/never.log"
grep -Fq ']: This expression does not produce a value' "$output_directory/never.log"

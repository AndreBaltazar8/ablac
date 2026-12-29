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

output="$output_directory/ok-known-types"
"$compiler" build "$project_root/tests/cases/unknown-type/ok-known-types.ab" -o "$output" >"$output.out" 2>"$output.err" ||
    { echo "unknown type: ok-known-types did not build" >&2; cat "$output.err" >&2; exit 1; }
[[ $("$output") == "4" ]] || { echo "unknown type: ok-known-types printed something else" >&2; exit 1; }
"$compiler" build "$project_root/tests/cases/unknown-type/ok-spelled-types.ab" -o "$output_directory/ok-spelled-types" >"$output_directory/spelled.out" 2>"$output_directory/spelled.err" ||
    { echo "unknown type: ok-spelled-types did not build" >&2; cat "$output_directory/spelled.err" >&2; exit 1; }
echo "unknown type: ${#fixtures[@]} refused signatures rejected once each, the known types build"

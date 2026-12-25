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

output="$output_directory/ok-known-types"
"$compiler" build "$project_root/tests/cases/unknown-type/ok-known-types.ab" -o "$output" >"$output.out" 2>"$output.err" ||
    { echo "unknown type: ok-known-types did not build" >&2; cat "$output.err" >&2; exit 1; }
[[ $("$output") == "4" ]] || { echo "unknown type: ok-known-types printed something else" >&2; exit 1; }
"$compiler" build "$project_root/tests/cases/unknown-type/ok-spelled-types.ab" -o "$output_directory/ok-spelled-types" >"$output_directory/spelled.out" 2>"$output_directory/spelled.err" ||
    { echo "unknown type: ok-spelled-types did not build" >&2; cat "$output_directory/spelled.err" >&2; exit 1; }
echo "unknown type: ${#fixtures[@]} refused signatures rejected once each, the known types build"

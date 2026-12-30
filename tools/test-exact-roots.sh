#!/usr/bin/env bash
# Root frames by exact liveness (tests/cases/exact-roots): a variable that a collection can find still needed is a root: across a call, at
# the safe point a function's start or a lazily pushed frame runs, around a loop's back edge, on one path only, in a defer, a generator, a
# task, a thread and a closure. Code that takes a raw address keeps its variables rooted after their last use. Every case must hold with a
# collection at every safe point and what it frees overwritten. A function whose variables nothing reads after a collection has no root frame,
# unless it is trusted.
set -euo pipefail
# The frames are read from the module's LLVM text.
export ABLA_KEEP_LLVM_TEXT=1
# A development build describes every variable to a debugger and keeps its roots.
unset ABLA_TEST_FAST_BUILDS
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
[[ $(uname -s) == Linux ]] || { echo 'exact roots: Linux only'; exit 0; }
out="$root/build/exact-roots"
rm -rf "$out"
mkdir -p "$out"
cases=(parameter-across parameter-entry parameter-site parameter-path parameter-loop local-loop local-continue local-site local-join
    temporary-site temporary-parameter temporary-loop argument-last argument-across argument-unread
    defer null-return generator task task-alone generator-alone thread closure raw-parameter raw-local raw-block raw-lambda frames)
"$compiler" build tests/cases/exact-roots/main.ab -o "$out/main" --no-cache > "$out/build.log" 2>&1 \
    || { cat "$out/build.log" >&2; echo 'exact roots: did not build' >&2; exit 1; }
failed=0
for variant in "ABLA_GC_X=0" "ABLA_GC_STRESS=1 ABLA_GC_POISON=1"; do
    # One process a case: one that crashes does not hide the others.
    for name in "${cases[@]}"; do
        status=0
        env $variant ABLA_ROOT_CASE="$name" timeout 120 "$out/main" > "$out/run.out" 2>&1 || status=$?
        [[ $status -eq 0 && $(cat "$out/run.out") == "$name=0" ]] ||
            { echo "exact roots ($variant): $name: status $status, $(tail -n 1 "$out/run.out")" >&2; failed=1; }
    done
done
[[ $failed -eq 0 ]] || exit 1

# A function too large to search for every variable: 120 strings read again after 300 conditions, the last collection before all of them (so
# each search walks back over every condition). What the search leaves undecided stays a root.
expected=7
for ((i = 0; i < 120; i++)); do expected=$((expected + 66 + ${#i})); done
{
    echo 'import "abla/memory"'
    echo 'fun name(index: int): string = "held-$index-${"abc".repeat(20)}"'
    echo 'fun large(number: int): int {'
    echo '    var total = 0'
    for ((i = 0; i < 120; i++)); do echo "    val held$i = name($i)"; done
    echo '    memoryCollect()'
    for ((i = 0; i < 300; i++)); do echo "    if (number == $i) total += number"; done
    for ((i = 0; i < 120; i++)); do echo "    total += held$i.size"; done
    echo '    total'
    echo '}'
    echo 'fun main(): int = if (large(7) == '"$expected"') 0 else 1'
} > "$out/large.ab"
"$compiler" build "$out/large.ab" -o "$out/large" --no-cache > "$out/build.log" 2>&1 \
    || { cat "$out/build.log" >&2; echo 'exact roots: the large function did not build' >&2; exit 1; }
status=0
ABLA_GC_STRESS=1 ABLA_GC_POISON=1 timeout 120 "$out/large" > "$out/run.out" 2>&1 || status=$?
[[ $status -eq 0 ]] || { echo "exact roots: the large function lost a variable: status $status, $(tail -n 1 "$out/run.out")" >&2; exit 1; }

# The module text of one function.
body() {
    local attribute
    attribute=$(sed -n 's/^attributes \(#[0-9]*\) = .*"abla.source"="'"$1"'".*/\1/p' "$out/main.ll")
    [[ -n $attribute ]] || { echo "exact roots: $1 is not in the module text" >&2; exit 1; }
    awk -v attribute="$attribute" '
        /^define / && index($0, " " attribute " {") { inside = 1 }
        inside { print }
        inside && /^}/ { exit }' "$out/main.ll"
}
frameless=$(body framelessLoop)
framed=$(body framedLoop)
grep -q 'gc\.frame' <<<"$framed" || { echo 'exact roots: the trusted loop has no root frame' >&2; exit 1; }
if grep -q 'gc\.frame' <<<"$frameless"; then
    echo 'exact roots: a loop roots variables no collection finds needed' >&2
    exit 1
fi
echo "exact roots: ${#cases[@]} cases hold, with a collection at every safe point too"

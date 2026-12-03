#!/usr/bin/env bash
# A chain of `as?` (`x as? A as? B as? C`) is x when it is an instance of every class, else null, and a long one builds in time. Each link was
# lowered as a diamond with a local of its own, so the optimizer took n links in n² (1000 links 1 s, 4000 links 22 s); the chain is now one result
# with one test per link.
# (A cast to an interface answers null here even for an instance, so every chain this program can write is null: what the semantic part checks is
# that a chain agrees with its links, evaluates its operand once and gives null for a null. A chain that tests only its outermost link is the
# mutant it catches.)
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/build/cast-chain"
rm -rf "$out"
mkdir -p "$out"
fail() { echo "cast chain: $*" >&2; exit 1; }
# links COUNT: COUNT links `as? I` (an interface value cast to its interface again; a class cannot be cast again, nor to an interface).
links() { local i; for ((i = 0; i < $1; i++)); do printf ' as? I'; done; }
{
    cat <<'EOF'
interface I { fun f(): int }
class Both() : I { fun f(): int = 1 }
class OnlyI() : I { fun f(): int = 10 }
var produced = 0
fun produce(): I {
    produced = produced + 1
    Both()
}
// A chain ending in a class is null exactly when one of its links is: the same answer as each link alone gives (so the test holds whatever
// a cast to an interface answers).
fun holds(v: I?): bool {
    val first = v as? I
    val last = v as? Both
    val expectedNull = first == null || last == null
    val short = v as? I as? I as? Both
    if ((short == null) != expectedNull) return false
EOF
    printf '    val long = v'; links 9000; printf ' as? Both\n'
    cat <<'EOF'
    return (long == null) == expectedNull
}
fun main: int {
    val both: I = Both()
    val onlyI: I = OnlyI()
    val none: I? = null
    // a class value is the value, or null
    if ((both as? Both) == null || (onlyI as? Both) != null) return 1
    if (!holds(both)) return 2
    if (!holds(onlyI)) return 3
    if (!holds(none)) return 4
    // the operand of a chain is evaluated once
    produced = 0
    val made = produce() as? I as? I as? Both
    if (produced != 1) return 5
    return 0
}
EOF
} > "$out/chain.ab"
# The chain of 9000 links builds in a few seconds now and takes minutes before: the target is 20 s, and the build is ended at 60 s, so a slow
# runner does not fail it and the compiler before does.
begin=$SECONDS
timeout -k 5 60 "$compiler" build "$out/chain.ab" -o "$out/chain" --no-cache > "$out/build.txt" 2>&1 ||
    { head -c 600 "$out/build.txt" >&2; fail "a chain of 9000 links did not build in 60 s (target 20 s; $((SECONDS - begin)) s taken)"; }
echo "cast chain: a chain of 9000 links built in $((SECONDS - begin)) s (target 20 s, limit 60 s)"
set +e
"$out/chain"
status=$?
set -e
[[ $status -eq 0 ]] || fail "the chains answered $status, expected 0 (1: a class cast, 2 to 4: a chain unlike its links for both, onlyI, null; 5: the operand evaluated other than once)"
echo "cast chain: a chain is null exactly when one of its links is, and evaluates its operand once"

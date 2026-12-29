#!/usr/bin/env bash
# The overload probe types only the bodies that may resolve an overload or an
# operator. With ABLA_OVERLOAD_CHECK=1 the compiler also probes every body
# spelled like a candidate and fails the build if the two differ; these builds
# must pass that check and behave as before.
set -euo pipefail

project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
compiler=${1:-$project_root/build/ablac}
output_root=$project_root/build/overload-probe-filter-test
export ABLA_OVERLOAD_CHECK=1

mkdir -p "$output_root"
for program in overload-probe-filter overloads compound-assignment; do
    "$compiler" build \
        "$project_root/tests/cases/modules/$program.ab" \
        -o "$output_root/$program" --no-cache
    set +e
    "$output_root/$program"
    status=$?
    set -e
    test "$status" -eq 42
done

# The only operator with a declared receiver comes after the free overloads.
# Its caller sees the receiver type through a factory and an inferred result.
cat > "$output_root/late.ab" <<'EOF_LATE'
fun pick(n: int): int = n
fun pick(s: string): int = s.size
class Amount(val value: int)
fun make(): Amount = Amount(40)
fun inferred() = make()
fun total(): int = inferred() + 2
fun main: int = pick(total())
operator fun Amount.plus(n: int): int = this.value + n
EOF_LATE
"$compiler" build "$output_root/late.ab" -o "$output_root/late" --no-cache
status=0
"$output_root/late" || status=$?
test "$status" -eq 42

for type in u32x4 secretU32 uint128; do
    cat >"$output_root/$type.ab" <<EOF_CASE
operator fun $type.plus(other: $type): $type = this
fun witness(value: $type): $type = value + value
fun main: int = 0
EOF_CASE
done
cat >"$output_root/inferred.ab" <<'EOF_CASE'
class Provider(val n: uint128)
fun start(p: Provider): uint128 = p.n
fun first(p: Provider) = start(p)
fun second(p: Provider) = first(p)
operator fun uint128.plus(other: int): int = other
fun witness(p: Provider): int = second(p) + 1
fun main: int = 0
EOF_CASE
for type in u32x4 secretU32 uint128 inferred; do
    "$compiler" --emit-llvm --offline "$output_root/$type.ab" > /dev/null
done

# Newly shipped built-in operator owners need an explicit probe policy.
{
    echo 'import "../../src/simd_types.ab"'
    echo 'fun classified(name: string): bool = bootstrapOverloadMachineOwner(name) || bootstrapOverloadAlwaysProbeOwner(name)'
    echo 'fun main: int {'
    # Include named machine types before their first operator ships. Vector
    # shapes and secrets use the same predicates as the type checker.
    grep -oE '"[[:alnum:]_]+"' "$project_root/src/simd_types.ab" | LC_ALL=C sort -u |
        while read -r name; do
            printf '    if (bootstrapIsMachineValueType(%s) && !classified(%s)) return 1\n' "$name" "$name"
        done
    grep -rhE --include='*.ab' 'operator fun [[:alnum:]_]+\.' "$project_root/stdlib/abla" |
        sed -E 's/.*operator fun ([[:alnum:]_]+)\..*/\1/' | LC_ALL=C sort -u |
        while read -r owner; do
            printf '    if (!classified("%s")) return 1\n' "$owner"
        done
    echo '    0'
    echo '}'
} > "$output_root/owners.ab"
"$compiler" build --fast --offline --no-cache "$output_root/owners.ab" -o "$output_root/owners"
"$output_root/owners"

# A region outside the probe is still checked by the final pass. Also put
# the overloaded call inside the region to exercise the other selection.
for value in 'pick(40)' '40'; do
    cat > "$output_root/region.ab" <<EOF
fun pick(n: int): int = n + 2
fun pick(s: string): int = s.size
fun answer(): int = region { $value }
fun main: int = if (answer() == 40) pick(40) else answer()
EOF
    "$compiler" --emit-llvm "$output_root/region.ab" > /dev/null
done
cat >> "$output_root/region.ab" <<'EOF'
fun escape(n: int): int {
    var saved = ""
    val size = region {
        saved = "$n!"
        0
    }
    saved.size + size
}
EOF
if "$compiler" --emit-llvm "$output_root/region.ab" > /dev/null 2>"$output_root/escape.log"; then exit 1; fi
grep -q 'region.escape' "$output_root/escape.log"

set +e
"$compiler" build \
    "$project_root/tests/cases/modules/overload-ambiguous.ab" \
    -o "$output_root/overload-ambiguous" --no-cache > "$output_root/ambiguous.log" 2>&1
status=$?
set -e
test "$status" -ne 0
grep -q 'call.overload-ambiguous:pick(P,Q)' "$output_root/ambiguous.log"
if grep -q 'overload.check' "$output_root/ambiguous.log"; then exit 1; fi
echo "overload probe filter: the filtered probe matches the full one"

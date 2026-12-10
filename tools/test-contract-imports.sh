#!/usr/bin/env bash
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
if [[ $compiler != /* ]]; then compiler="$project_root/$compiler"; fi
output="$project_root/build/contract-import-tests"
mkdir -p -- "$output"

"$compiler" build \
    "$project_root/tests/cases/modules/contract-import.ab" \
    -o "$output/contract-program" --no-cache
set +e
"$project_root/tools/run-limited.sh" "$output/contract-program"
status=$?
set -e
[[ $status -eq 42 ]] || exit 1

"$compiler" build \
    "$project_root/tests/cases/modules/contract-reflection.ab" \
    -o "$output/reflection-program" --no-cache
[[ $("$project_root/tools/run-limited.sh" "$output/reflection-program") == "2 0 2 Second" ]] || exit 1

"$compiler" build \
    "$project_root/tests/cases/modules/contract-effect-import.ab" \
    -o "$output/effect-program" --no-cache
set +e
"$project_root/tools/run-limited.sh" "$output/effect-program"
status=$?
set -e
[[ $status -eq 42 ]] || exit 1

"$compiler" build \
    "$project_root/tests/cases/modules/contract-import-ordinary.ab" \
    -o "$output/ordinary-program" --no-cache
set +e
"$project_root/tools/run-limited.sh" "$output/ordinary-program"
status=$?
set -e
[[ $status -eq 42 ]] || exit 1

# One program with both imports, whichever comes first, aliased or not.
for both in contract-both contract-both-client-first contract-both-plain contract-shape-ordinary; do
    "$compiler" build \
        "$project_root/tests/cases/modules/$both.ab" \
        -o "$output/$both-program" --no-cache
    set +e
    "$project_root/tools/run-limited.sh" "$output/$both-program"
    status=$?
    set -e
    [[ $status -eq 42 ]] || { echo "$both: exit $status"; exit 1; }
done

set +e
"$compiler" --emit-llvm \
    "$project_root/tests/cases/modules/invalid-contract-call-unconsumed-both.ab" \
    > "$output/unconsumed-both.ll" 2> "$output/unconsumed-both.err"
invalid_status=$?
set -e
[[ $invalid_status -ne 0 ]] || exit 1
grep -q 'error\[E_CONTRACT_CALL_NOT_CONSUMED\]:' \
    "$output/unconsumed-both.err"
grep -q 'remoteIncrement' "$output/unconsumed-both.err"

# The client's shape import doesn't bring the contract's module in.
"$compiler" --emit-llvm \
    "$project_root/tests/cases/modules/contract-shape-ordinary.ab" \
    > "$output/shape-ordinary.ll"
grep -q 'serverAdd' "$output/shape-ordinary.ll"
! grep -Eq 'contract:|remoteIncrement|serverRuntimeState' "$output/shape-ordinary.ll" || exit 1

set +e
"$compiler" --emit-llvm \
    "$project_root/tests/cases/modules/invalid-contract-call-unconsumed.ab" \
    > "$output/unconsumed.ll" 2> "$output/unconsumed.err"
invalid_status=$?
set -e
[[ $invalid_status -ne 0 ]] || exit 1
grep -q 'error\[E_CONTRACT_CALL_NOT_CONSUMED\]:' \
    "$output/unconsumed.err"
grep -q 'remoteIncrement' "$output/unconsumed.err"
grep -q '0 IR' "$output/unconsumed.err"

# A contract call left in a program with a `#` site: the site's typed requests allow contract calls, and lowering used to drop the
# program without a word (the JIT tier then crashed in LLVM). Each tier says so, before any site runs.
for tier in interp jit auto; do
    set +e
    ABLA_COMPILE_EVAL=$tier "$compiler" build \
        "$project_root/tests/cases/modules/invalid-contract-call-unconsumed-compile.ab" \
        -o "$output/unconsumed-compile-$tier" --no-cache > "$output/unconsumed-compile-$tier.err" 2>&1
    invalid_status=$?
    set -e
    [[ $invalid_status -eq 1 ]] || { cat "$output/unconsumed-compile-$tier.err" >&2; echo "unconsumed contract call with a compile-time site ($tier): status $invalid_status" >&2; exit 1; }
    grep -q 'error\[E_CONTRACT_CALL_NOT_CONSUMED\]:' "$output/unconsumed-compile-$tier.err"
    grep -q 'remoteIncrement' "$output/unconsumed-compile-$tier.err"
done

temporary=$(mktemp -d "$output/cache-identity.XXXXXX")
trap 'rm -rf -- "$temporary"' EXIT
sed -e 's/contract-provider\.ab/provider.ab/' -e 's/contract-backend\.ab/backend.ab/' \
    "$project_root/tests/cases/modules/contract-import.ab" > "$temporary/root.ab"
cp "$project_root/tests/cases/modules/contract-provider.ab" "$temporary/provider.ab"
sed 's/contract-server-support\.ab/support.ab/' \
    "$project_root/tests/cases/modules/contract-backend.ab" > "$temporary/backend.ab"
cp "$project_root/tests/cases/modules/contract-server-support.ab" \
    "$temporary/support.ab"
"$compiler" --emit-llvm "$temporary/root.ab" > "$temporary/before.ll"
sed 's/serverAdd(value, bonus)/serverAdd(value + 0, bonus)/' \
    "$temporary/backend.ab" > "$temporary/backend.next"
mv "$temporary/backend.next" "$temporary/backend.ab"
"$compiler" --emit-llvm "$temporary/root.ab" > "$temporary/after.ll"
cmp "$temporary/before.ll" "$temporary/after.ll"
! grep -Eq 'contract:|remoteIncrement|serverAdd|serverRuntimeState' \
    "$temporary/before.ll" || exit 1
sed 's/@rpc/@changedContract/' "$temporary/backend.ab" > "$temporary/backend.next"
mv "$temporary/backend.next" "$temporary/backend.ab"
"$compiler" --emit-llvm "$temporary/root.ab" > "$temporary/changed.ll"
! cmp -s "$temporary/before.ll" "$temporary/changed.ll" || exit 1

printf '%s\n' \
    'contract imports: typed consumption + implementation isolation + stable body cache identity + rejection passed'

visibility="$project_root/tests/cases/contract-visibility"
for valid in main library-main cycle-main unused-signature; do
    "$compiler" build "$visibility/$valid.ab" -o "$output/strict-$valid" \
        --fast --no-cache --strict-imports
    set +e
    "$output/strict-$valid"
    status=$?
    set -e
    [[ $status -eq 42 ]] || exit 1
done

# Prove the body-only dependency is poisonous if it is actually loaded.
if "$compiler" --emit-llvm "$visibility/implementation-only.ab" \
    > "$output/body-only.ll" 2> "$output/body-only.err"; then
    echo "contract visibility: body-only poison unexpectedly compiled"; exit 1
fi
grep -qF 'error[E_IMPORT_NOT_FOUND]' "$output/body-only.err" || exit 1

for invalid in missing-type contract-first ordinary-first unused-signature-full-first unused-signature-full-last; do
    if "$compiler" build "$visibility/$invalid.ab" -o "$output/$invalid" \
        --fast --no-cache --strict-imports > "$output/$invalid.err" 2>&1; then
        echo "contract visibility: $invalid unexpectedly compiled"; exit 1
    fi
    name=helper
    case $invalid in missing-type|unused-signature-full-*) name=HiddenType ;; esac
    grep -qF "error[E_NAME_NOT_IMPORTED]: \`$name\`" "$output/$invalid.err" || \
        { cat "$output/$invalid.err"; exit 1; }
done

# Flat programs keep their existing whole-program name resolution in either
# order, including the implementation reference forbidden in strict mode.
for flat in main contract-first ordinary-first; do
    "$compiler" build "$visibility/$flat.ab" -o "$output/flat-$flat" --fast --no-cache --flat-imports
    set +e
    "$output/flat-$flat"
    status=$?
    set -e
    [[ $status -eq 42 ]] || exit 1
done

# Projected dependencies do not become remote APIs. An explicit contract
# import still exposes every root function, whether it is first or last.
projection="$project_root/tests/cases/contract-projection"
for name in main explicit-first explicit-last; do
    "$compiler" build "$projection/$name.ab" -o "$output/projection-$name" --fast --no-cache
    status=0
    "$output/projection-$name" || status=$?
    expected=2
    [[ $name != main ]] || expected=1
    [[ $status -eq $expected ]] || { echo "contract projection $name: $status != $expected"; exit 1; }
done

# Ordinary provider/consumer cycles keep v0.2.45's registration order.
registrations="$project_root/tests/cases/contract-registration"
for name in contract-first ordinary-first; do
    "$compiler" build "$registrations/$name.ab" -o "$output/registration-$name" --fast --no-cache
    status=0
    "$output/registration-$name" || status=$?
    [[ $status -eq 42 ]] || { echo "contract registration $name: $status"; exit 1; }
    "$compiler" --emit-llvm "$registrations/$name.ab" > "$output/registration-$name-first.ll"
    "$compiler" --emit-llvm "$registrations/$name.ab" > "$output/registration-$name-second.ll"
    cmp "$output/registration-$name-first.ll" "$output/registration-$name-second.ll"
done
printf '%s\n' 'contract projection: strict surface, dependency types and root signatures passed'

# A contract edge sees the same names whether its target is also loaded in full or only projected (CONTRACT-REAL-DECLARATION:
# it can't differ). A module imported as a contract keeps only signatures, so what it names in a default or a method body is
# not resolved either way; and a private function is refused by name through a contract import, as through a plain one.
real="$project_root/tests/cases/contract-real"
for name in full projected; do
    "$compiler" build "$real/$name.ab" -o "$output/real-$name" --fast --no-cache --strict-imports
    status=0
    "$output/real-$name" || status=$?
    [[ $status -eq 42 ]] || { echo "contract real $name: $status != 42"; exit 1; }
done
if "$compiler" build "$real/private-call.ab" -o "$output/real-private-call" \
    --fast --no-cache --strict-imports > "$output/real-private-call.err" 2>&1; then
    echo "contract real: a private function was callable through a contract import"; exit 1
fi
grep -qF 'error[E_NAME_PRIVATE]: `hidden`' "$output/real-private-call.err" || \
    { cat "$output/real-private-call.err"; exit 1; }
printf '%s\n' 'contract real declaration: same names with the target full or projected, private refused passed'

# A contract carries a class its module reaches only through another module's
# import: the declaring module is loaded for the contract, the module between is
# not, and a module the program also imports in full stays whole in either order (flat: the class is reached
# through another module's import).
transitive="$project_root/tests/cases/contract-transitive"
for name in contract-only full-first contract-first api-full-elsewhere api-full-first json-full-elsewhere; do
    "$compiler" build "$transitive/$name.ab" -o "$output/transitive-$name" --fast --no-cache --flat-imports
    status=0
    "$output/transitive-$name" || status=$?
    [[ $status -eq 42 ]] || { echo "contract transitive $name: $status != 42"; exit 1; }
done
printf '%s\n' 'contract transitive: class reached through another module passed'

# A module imported for its contract and in full has the same import checks whichever view loads first.
# Both ambiguity fixtures declare overlapping `shared` functions without using either of them.
upgrade="$project_root/tests/cases/import-edge-upgrade"
for name in ambiguous ambiguous-later; do
    for order in contract-first full-first; do
        program="$output/upgrade-$name-$order"
        "$compiler" build "$upgrade/$name/$order.ab" -o "$program" --fast --no-cache
        "$program"
    done
done

# Duplicate aliases, duplicate targets and alias/declaration collisions are import errors in either order.
# Explicit eager checking also rejects an unused overlap, once whichever view loads first.
import_errors() { grep -o 'error\[E_IMPORT_[A-Z_]*\]' "$1" | sort | uniq -c | sed 's/^ *//'; }
for name in dup-alias dup-target collision ambiguous ambiguous-later; do
    flags=()
    case "$name" in ambiguous*) flags+=(--strict-imports=error) ;; esac
    for order in contract-first full-first; do
        if "$compiler" build "$upgrade/$name/$order.ab" -o "$output/upgrade-$name-$order" --fast --no-cache "${flags[@]}" \
            > "$output/upgrade-$name-$order.err" 2>&1; then
            echo "import edge upgrade: $name/$order unexpectedly compiled"; exit 1
        fi
    done
    if [[ $name == ambiguous* && $(import_errors "$output/upgrade-$name-full-first.err") != '1 error[E_IMPORT_UNQUALIFIED_AMBIGUOUS]' ]]; then
        echo "import edge upgrade: $name did not report one eager ambiguity"
        cat "$output/upgrade-$name-full-first.err"
        exit 1
    fi
    [[ -n $(import_errors "$output/upgrade-$name-full-first.err") ]] || { echo "import edge upgrade: $name reports no import error"; exit 1; }
    [[ $(import_errors "$output/upgrade-$name-contract-first.err") == "$(import_errors "$output/upgrade-$name-full-first.err")" ]] || {
        echo "import edge upgrade: $name differs by order:"
        diff <(import_errors "$output/upgrade-$name-contract-first.err") <(import_errors "$output/upgrade-$name-full-first.err") || true
        exit 1
    }
done
printf '%s\n' 'import edge upgrade: unused overlaps build and eager checks agree in both orders'

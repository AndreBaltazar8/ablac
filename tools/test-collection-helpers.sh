#!/usr/bin/env bash
# isEmpty, isNotEmpty, first, last (no import), any, all, contains (abla/array) and getOrDefault (abla/map):
# the module cases build and run in every profile and under GC stress, and each refused use says why.
set -euo pipefail
compiler=${1:-build/ablac}
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
if [[ $compiler != /* ]]; then compiler=$root/$compiler; fi
out=build/collection-helpers-test
mkdir -p "$out"

# Both cases print their drop log and end with 42 when every check held.
for case in collection-helpers borrow-result-in-callee; do
    for profile in fast o1 release; do
        flags=()
        if [[ $profile == fast ]]; then flags=(--fast); fi
        if [[ $profile == o1 ]]; then flags=(--o1); fi
        "$compiler" build "tests/cases/modules/$case.ab" -o "$out/$case-$profile" ${flags[@]+"${flags[@]}"} --no-cache
        for stress in 0 1; do
            status=0
            ABLA_GC_STRESS=$stress "$out/$case-$profile" > "$out/$case-$profile.log" 2>&1 || status=$?
            [[ $status == 42 ]] || { cat "$out/$case-$profile.log" >&2; echo "$case ($profile, stress $stress): exit $status, not 42" >&2; exit 1; }
        done
    done
done
grep -Fxq ' D1 D2 D10 D20 D30 D1 D2 D3' "$out/collection-helpers-fast.log" || { cat "$out/collection-helpers-fast.log" >&2; exit 1; }
grep -Fxq ' D10 D20 D30 D40 D50 D60' "$out/borrow-result-in-callee-fast.log" || { cat "$out/borrow-result-in-callee-fast.log" >&2; exit 1; }

# Programs that run to 42: members under `#` without a grant, an extension written for one receiver type, and a built-in one without its import.
for name in compile-time specific-extension any-without-import; do
    "$compiler" build "tests/cases/collection-helpers/$name.ab" -o "$out/$name" --fast --no-cache
    status=0
    "$out/$name" > "$out/$name.log" 2>&1 || status=$?
    [[ $status == 42 ]] || { cat "$out/$name.log" >&2; echo "$name: exit $status, not 42" >&2; exit 1; }
done

# fixture|the error code each must give|a phrase its help must carry ("" for none)
refused=(
    'contains-object|method.unknown:array:Point.contains|xs.any'
    'get-or-default-object|map.member:getOrDefault|use `.get` with `??` for a default'
    'first-moved|ownership.borrow-move:first|'
    'last-held-over-append|E_BORROW_CONFLICT|'
    'first-returned|ownership.borrow-escape:function.keep|'
    'last-of-objects-is-read-only|ownership.borrow-mutation:member.assign|'
    'own-isempty|generic.overload:isEmpty|'
)
for entry in "${refused[@]}"; do
    IFS='|' read -r name code help <<< "$entry"
    log="$out/$name.log"
    if "$compiler" --emit-llvm "tests/cases/collection-helpers/$name.ab" > /dev/null 2> "$log"; then
        echo "$name unexpectedly compiled" >&2; exit 1
    fi
    grep -Fq "$code" "$log" || { cat "$log" >&2; echo "$name: no $code" >&2; exit 1; }
    if [[ -n $help ]]; then grep -Fq "$help" "$log" || { cat "$log" >&2; echo "$name: help lacks '$help'" >&2; exit 1; }; fi
done
node tools/test-optional-reads.mjs "$compiler"
echo 'collection helpers: every profile and GC stress, resources only looked at, refused uses explained'

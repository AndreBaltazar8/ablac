#!/usr/bin/env bash
# C functions called through their address (abla/unsafe/native's ablaUnsafeCall..., as Vulkan, CUDA and Objective-C are) call back into
# Abla code that collects, while the caller holds a value of each kind (tests/cases/gc-pointer-call-roots): each must still be there
# after the call. manual.ab does it in a program that collects only by hand, by name as well. Plain, with ABLA_GC_POISON=1 (a collection
# overwrites what it frees), with ABLA_GC_STRESS=1 (a collection at every safe point) and with both, in a release and a --fast build;
# plain and poisoned in an in-process run.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
case $(uname -s) in Linux|Darwin) ;; *) echo 'gc pointer call roots: Linux and macOS only'; exit 0 ;; esac
cases=tests/cases/gc-pointer-call-roots
out="$root/build/gc-pointer-call-roots"
rm -rf "$out"
mkdir -p "$out"
check() {
    local name=$1 variant status result
    local variants=(ABLA_GC_X=0 ABLA_GC_POISON=1)
    # An in-process run would put the whole compiler under stress as well.
    [[ $name == *' run' ]] || variants+=(ABLA_GC_STRESS=1 'ABLA_GC_POISON=1 ABLA_GC_STRESS=1')
    shift
    for variant in "${variants[@]}"; do
        status=0
        # shellcheck disable=SC2086 # two assignments in one variant
        result=$(env $variant "$@" 2>&1) || status=$?
        [[ $status -eq 0 && $result == 'gc pointer call roots ok:'* ]] ||
            { echo "gc pointer call roots ($name, $variant): status $status: ${result:0:600}" >&2; exit 1; }
    done
    echo "gc pointer call roots ($name): $result"
}
for program in main manual; do
    for mode in release fast; do
        flags=(--no-cache)
        [[ $mode == fast ]] && flags+=(--fast)
        "$compiler" build "$cases/$program.ab" -o "$out/$program-$mode" "${flags[@]}" > "$out/$program-$mode.log" 2>&1 ||
            { cat "$out/$program-$mode.log" >&2; echo "gc pointer call roots: $program ($mode) did not build" >&2; exit 1; }
        check "$program $mode" "$out/$program-$mode"
    done
    check "$program run" "$compiler" run "$cases/$program.ab"
done

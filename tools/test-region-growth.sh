#!/usr/bin/env bash
# Storage an outer container gets while a region is active outlives the region (tests/cases/region-growth): an array, a
# map (its rehash and the boxing of a removal), an object's extension-field overflow and a ByteBuffer field (grown through
# a method) declared outside a region and grown inside it, a map cleared inside one, and an outer region's array grown in an inner
# one, each read
# after another region reused the memory. Also the last raw block of a region giving back its unused end (shrink.ab).
# Each program builds fast and for release, and runs plainly, with GC stress and with ABLA_MEMORY_RESET_POISON=1 (a
# stale read then finds the poison word). Then the headers of a region's blocks (blocks.ab): a safe point under stress reads every page block by
# block, and notices a wrong one.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/build/region-growth"
mkdir -p "$out"
cd "$root"
for test_case in main nested bytes shrink clear; do
    source="tests/cases/region-growth/$test_case.ab"
    expected=$(sed -n '/^\/\/ output:$/,$p' "$source" | sed '1d; s|^// ||')
    for mode in --fast ""; do
        # shellcheck disable=SC2086
        "$compiler" build "$source" -o "$out/program" $mode --no-cache \
            >"$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
        for environment in ABLA_GC_STRESS=0 ABLA_GC_STRESS=1 ABLA_MEMORY_RESET_POISON=1; do
            result=$(env "$environment" "$root/tools/run-limited.sh" "$out/program" 2>&1) || result="failed: $result"
            [[ $result == "$expected" ]] || {
                echo "$test_case (mode '$mode', $environment): got" >&2
                echo "$result" >&2
                exit 1
            }
        done
    done
done
# An empty buffer still pays for its first stage under the live-byte limit.
"$compiler" build tests/cases/region-growth/stage-limit.ab -o "$out/limit" --no-cache
status=0
"$out/limit" >"$out/limit.log" 2>&1 || status=$?
if [[ $status != 101 ]] || ! grep -q 'memory limit exceeded' "$out/limit.log"; then
    cat "$out/limit.log" >&2
    echo "first stage: expected a memory-limit panic, got $status" >&2
    exit 1
fi
for mode in --fast ""; do
    # shellcheck disable=SC2086
    "$compiler" build tests/cases/region-growth/blocks.ab -o "$out/blocks" $mode --stdlib-internals --no-cache >"$out/blocks.log" 2>&1 ||
        { cat "$out/blocks.log" >&2; exit 1; }
    for environment in ABLA_GC_STRESS=0 ABLA_GC_STRESS=1; do
        result=$(env "$environment" "$root/tools/run-limited.sh" "$out/blocks" 2>&1) || result="failed: $result"
        [[ $result == 'blocks bad 0' ]] || { echo "blocks (mode '$mode', $environment): got $result" >&2; exit 1; }
    done
    for broken in extent region count; do
        if (ulimit -c 0; ABLA_GC_STRESS=1 "$root/tools/run-limited.sh" "$out/blocks" "$broken") >"$out/blocks.log" 2>&1; then
            echo "blocks (mode '$mode'): a wrong $broken passes the check" >&2
            exit 1
        fi
    done
done
echo 'region growth: outer containers keep the storage they grew inside regions, and every block of a region can be read from its header'

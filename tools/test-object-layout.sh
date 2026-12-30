#!/usr/bin/env bash
# Instances store their declared fields by kind (stdlib/abla/runtime/self/
# entry.ab): every kind reads and writes typed and by name and survives
# collections, natively (also when every safe point collects,
# ABLA_GC_STRESS=1) and in a WebAssembly module; instances cost what their
# fields' kinds do; and the compile-time lift carries every kind.
set -euo pipefail
compiler=${1:-build/ablac}
# The lift case builds from inside its case directory: keep a relative compiler
# path pointing where it did.
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/object-layout"
mkdir -p "$output_directory"

# One compile of tests/cases/object-layout/main.ab is nearly all of this test: 140 s with the libc-free static compiler on a free slot (one
# job, as its own check builds), 85 s with all jobs. In the v0.2.81 release run, with the suite's jobs beyond the runner's CPUs, the same
# test took 495 s for v0.2.79 and was ended at the launcher's 600 s wall limit for v0.2.81 (a build 5% slower on a free slot): give it the
# room the other compiler-heavy tests have when the suite oversubscribes the runner.
source "$project_root/tools/suite-wall-limit.sh"
extend_suite_wall_limit "object layout" 1200 600

run() { # program [environment or argument...]
    local program=$1 status word
    local -a environment=() arguments=()
    shift
    for word in "$@"; do
        if [[ $word == *=* ]]; then environment+=("$word"); else arguments+=("$word"); fi
    done
    set +e
    env ${environment[@]+"${environment[@]}"} ABLA_MAX_SECONDS=120 "$project_root/tools/run-limited.sh" \
        "$program" ${arguments[@]+"${arguments[@]}"} 2>&1
    status=$?
    set -e
    echo "status $status"
}

ABLA_KEEP_LLVM_TEXT=1 "$compiler" build "$project_root/tests/cases/object-layout/main.ab" \
    -o "$output_directory/layout" --no-cache > "$output_directory/layout.log" 2>&1 ||
    { cat "$output_directory/layout.log" >&2; exit 1; }
# Empty and Wide occupy 16 and 96 bytes. Both calls should pass the size and
# that the stores fill the instance (bits 31 and 30), leaving the descriptor
# lookup and most of the clearing out of allocation.
for encoded in -1073741808 -1073741728; do
    grep -Eq "call .*@abla_object_create\(.*i32 $encoded," "$output_directory/layout.ll" ||
        { echo "object layout: constructor size missing from the allocation call" >&2; exit 1; }
done
for stress in 0 1; do
    output=$(run "$output_directory/layout" ABLA_GC_STRESS=$stress)
    [[ $output == $'object layout: 0 failed\nobject sizes: 0 failed\nstatus 42' ]] ||
        { echo "object layout (ABLA_GC_STRESS=$stress): $output" >&2; exit 1; }
done

# A constructor's stores leave no byte of what the memory held before.
for mode in --fast ""; do
    "$compiler" build "$project_root/tests/cases/object-layout/filled.ab" -o "$output_directory/filled" --no-cache ${mode:+"$mode"} \
        > "$output_directory/filled.log" 2>&1 || { cat "$output_directory/filled.log" >&2; exit 1; }
    output=$(run "$output_directory/filled")
    [[ $output == $'filled objects: 776 bytes, 0 failed\nstatus 0' ]] ||
        { echo "object layout, filled (${mode:-release}): $output" >&2; exit 1; }
done

# The memory limit holds to the byte for objects on the heap and in a region.
for mode in --fast ""; do
    "$compiler" build "$project_root/tests/cases/object-layout/limit.ab" -o "$output_directory/limit" --no-cache ${mode:+"$mode"} \
        > "$output_directory/limit.log" 2>&1 || { cat "$output_directory/limit.log" >&2; exit 1; }
    for size in 24 48 128 136; do
        for region in 0 1; do
            output=$(run "$output_directory/limit" "$size" 10 0 "$region")
            [[ $output == "$((size * 10))"$'\nstatus 0' ]] ||
                { echo "object layout (${mode:-release}): ten $size-byte objects, region $region: $output" >&2; exit 1; }
            for over in "11 0" "10 1"; do
                read -r count less <<< "$over"
                output=$(run "$output_directory/limit" "$size" "$count" "$less" "$region")
                [[ $output == *'memory limit exceeded'*$'\nstatus 101' ]] ||
                    { echo "object layout (${mode:-release}): $count $size-byte objects, $less bytes less, region $region: $output" >&2; exit 1; }
            done
        done
    done
done

# Built at compile time (natively: the interpreter doesn't run the runtime's raw
# memory) and lifted into the program.
(cd "$project_root/tests/cases/object-layout/lift" && ABLA_COMPILE_EVAL=jit "$compiler" build \
    main.ab -o "$output_directory/lift" --no-cache > "$output_directory/lift.log" 2>&1) ||
    { cat "$output_directory/lift.log" >&2; exit 1; }
for stress in 0 1; do
    output=$(run "$output_directory/lift" ABLA_GC_STRESS=$stress)
    [[ $output == $'lifted object layout: 0 failed\nstatus 42' ]] ||
        { echo "object layout, lifted (ABLA_GC_STRESS=$stress): $output" >&2; exit 1; }
done

if command -v node >/dev/null 2>&1; then wasm_runner=node; else wasm_runner=bun; fi
(cd "$project_root" && "$compiler" build tests/cases/object-layout/build.ab \
    -o "$output_directory/wasm-driver" --no-cache > "$output_directory/wasm-driver.log" 2>&1) ||
    { cat "$output_directory/wasm-driver.log" >&2; exit 1; }
(cd "$project_root" && "$output_directory/wasm-driver")
wasm_output=$("$wasm_runner" "$project_root/tests/cases/object-layout/run.mjs" \
    "$output_directory/object-layout.wasm")
[[ $wasm_output == 0 ]] || { echo "object layout (WebAssembly): $wasm_output failed" >&2; exit 1; }
echo "object layout: every field kind typed, by name, collected (native, stressed, WebAssembly) and lifted; instances cost their fields' kinds; the memory limit holds to the byte"

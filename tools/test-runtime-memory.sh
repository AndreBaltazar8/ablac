#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
    printf 'usage: %s <self-hosted-compiler>\n' "$0" >&2
    exit 2
fi
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
compiler=$1
directory="$project_root/build/runtime-memory-test"
program="$directory/program"
limited_program="$directory/limited-program"
collector_program="$directory/collector-program"
host_collector_program="$directory/host-collector-program"
pressure_program="$directory/pressure-program"
global_container_program="$directory/global-container-program"
plain_ir="$directory/plain.ll"
collector_ir="$directory/collector.ll"
mkdir -p "$directory"
"$compiler" --emit-llvm \
    "$project_root/tests/cases/modules/runtime-memory-no-collector.ab" \
    > "$plain_ir"
if rg -q '^define .*@abla_(runtime|platform)_memory_(checkpoint|reset|live_bytes|limit|set_limit|collect)' "$plain_ir"; then
    echo 'generated module duplicated the portable memory runtime' >&2
    exit 1
fi
rg -q '^define (hidden|internal) void @abla_runtime_roots_push\(' "$plain_ir"
rg -q '^define (hidden|internal) void @abla_runtime_roots_pop\(' "$plain_ir"
rg -q '^define (hidden|internal) void @abla_runtime_memory_pressure\(\)' "$plain_ir"
"$compiler" build \
    "$project_root/tests/cases/modules/runtime-memory-global-container.ab" \
    -o "$global_container_program"
set +e
ABLA_MAX_MEMORY_MB=128 ABLA_MAX_SECONDS=10 \
    "$project_root/tools/run-limited.sh" "$global_container_program"
global_container_status=$?
set -e
[[ $global_container_status -eq 42 ]] || exit 1
"$compiler" --emit-llvm \
    "$project_root/tests/cases/modules/runtime-memory-collect.ab" \
    > "$collector_ir"
if rg -q '^declare .*@ablaRuntimeMemoryCollect' "$collector_ir"; then
    echo 'collector retained the retired external runtime boundary' >&2
    exit 1
fi
"$compiler" --emit-llvm \
    "$project_root/tests/cases/modules/runtime-memory-pressure.ab" \
    > "$directory/pressure.ll"
rg -q '^define (hidden|internal) void @abla_runtime_memory_pressure\(\)' \
    "$directory/pressure.ll"
rg -Fq 'call void @abla_runtime_memory_pressure()' \
    "$directory/pressure.ll"
loop_roots_program="$directory/loop-roots-program"
"$compiler" build \
    "$project_root/tests/cases/modules/runtime-memory-loop-roots.ab" \
    -o "$loop_roots_program"
set +e
ABLA_MAX_MEMORY_MB=256 ABLA_MAX_SECONDS=60 \
    "$project_root/tools/run-limited.sh" "$loop_roots_program"
status=$?
set -e
[[ $status -eq 42 ]] || exit 1
# (--sidecar: the packaged object is what the checks below read.)
"$compiler" build "$project_root/tests/cases/modules/runtime-memory.ab" \
    -o "$program" --sidecar
[[ -s $program.o ]] || exit 1
[[ ! -e $program.value-runtime.o ]] || exit 1
# Mach-O programs link the Darwin syscall adapter as their host object; no
# other host emits one.
if [[ $(uname -s) != Darwin ]]; then
    [[ ! -e $program.host.o ]] || exit 1
fi
# The last field is the symbol name; Mach-O prefixes C symbols with `_`.
if nm -u "$program.o" | awk '{print $NF}' | sed 's/^_//' |
    rg '^abla_' >/dev/null; then
    echo 'packaging object retained unresolved Abla runtime symbols' >&2
    exit 1
fi
set +e
ABLA_MAX_MEMORY_MB=128 ABLA_MAX_SECONDS=10 \
    "$project_root/tools/run-limited.sh" "$program"
status=$?
set -e
[[ $status -eq 42 ]] || exit 1
"$compiler" build \
    "$project_root/tests/cases/modules/runtime-memory-limit.ab" \
    -o "$limited_program"
set +e
ABLA_MAX_MEMORY_MB=128 ABLA_MAX_SECONDS=10 \
    "$project_root/tools/run-limited.sh" "$limited_program" \
    > "$directory/limited.out" 2> "$directory/limited.err"
limited_status=$?
set -e
[[ $limited_status -eq 101 ]] || exit 1
rg -q 'memory limit exceeded' "$directory/limited.err"
# The system refusing memory, below any limit of the runtime's own, says so rather than trapping.
"$compiler" build "$project_root/tests/cases/modules/runtime-out-of-memory.ab" -o "$directory/out-of-memory"
set +e
(ulimit -v 400000; "$directory/out-of-memory") > "$directory/out-of-memory.out" 2> "$directory/out-of-memory.err"
out_of_memory_status=$?
set -e
[[ $out_of_memory_status -eq 101 ]] || { echo "out of memory: exit $out_of_memory_status" >&2; exit 1; }
rg -q 'panic: out of memory: the system refused an allocation' "$directory/out-of-memory.err"
rg -q 'ABLA_MAX_MEMORY_MB' "$directory/out-of-memory.err"
"$compiler" build \
    "$project_root/tests/cases/modules/runtime-memory-collect.ab" \
    -o "$collector_program"
set +e
ABLA_MAX_MEMORY_MB=128 ABLA_MAX_SECONDS=10 \
    "$project_root/tools/run-limited.sh" "$collector_program"
collector_status=$?
set -e
[[ $collector_status -eq 42 ]] || exit 1
"$compiler" build \
    "$project_root/tests/cases/modules/runtime-memory-pressure.ab" \
    -o "$pressure_program"
set +e
ABLA_MAX_MEMORY_MB=128 ABLA_MAX_SECONDS=10 \
    "$project_root/tools/run-limited.sh" "$pressure_program"
pressure_status=$?
set -e
[[ $pressure_status -eq 42 ]] || exit 1
"$compiler" build \
    "$project_root/tests/cases/modules/runtime-memory-collect-host.ab" \
    -o "$host_collector_program"
set +e
ABLA_MAX_MEMORY_MB=128 ABLA_MAX_SECONDS=10 \
    "$project_root/tools/run-limited.sh" "$host_collector_program"
host_collector_status=$?
set -e
[[ $host_collector_status -eq 42 ]] || exit 1
census_program="$directory/census-program"
"$compiler" build \
    "$project_root/tests/cases/modules/runtime-memory-census.ab" \
    -o "$census_program"
set +e
ABLA_MAX_MEMORY_MB=128 ABLA_MAX_SECONDS=10 \
    "$project_root/tools/run-limited.sh" "$census_program"
census_status=$?
set -e
[[ $census_status -eq 42 ]] || exit 1
# Reachable data kept just under the limit: the program stops with the limit's
# panic, in seconds, instead of collecting at nearly every allocating call.
near_limit_program="$directory/near-limit-program"
"$compiler" build \
    "$project_root/tests/cases/modules/runtime-memory-near-limit.ab" \
    -o "$near_limit_program"
set +e
ABLA_MAX_MEMORY_MB=128 ABLA_MAX_SECONDS=20 \
    "$project_root/tools/run-limited.sh" "$near_limit_program" \
    > "$directory/near-limit.out" 2> "$directory/near-limit.err"
near_limit_status=$?
set -e
[[ $near_limit_status -eq 101 ]] || exit 1
rg -q 'memory limit exceeded' "$directory/near-limit.err"
# Live data at each share of the limit around three quarters: as few collections there as on either side.
"$compiler" build "$project_root/tests/cases/gc-limit-room/main.ab" -o "$directory/limit-room"
set +e
ABLA_MAX_MEMORY_MB=128 ABLA_MAX_SECONDS=20 "$project_root/tools/run-limited.sh" "$directory/limit-room" > "$directory/limit-room.out" 2>&1
limit_room_status=$?
set -e
[[ $limit_room_status -eq 42 ]] || { cat "$directory/limit-room.out" >&2; exit 1; }
if [[ $(uname -sm) == 'Linux x86_64' ]]; then
    fixture=$("$project_root/tools/runtime-fixture.sh" \
        "$project_root/tests/cases/runtime-memory-array-prefix.ab" "$directory/array-prefix")
    # Background freeing is selected from calls in the program, outside the copied runtime module.
    cat >"$fixture" <<'ABLA'
import "abla/memory"
import "abla/process/arguments"
import "abla/runtime/fixtures/runtime-memory-array-prefix"

fun main: int {
    if (processArgument(0) == "parallel") memorySetBackgroundFree(true)
    runtimeFixtureMain()
}
ABLA
    program="$directory/array-prefix/program"
    ABLA_STDLIB="$directory/array-prefix/stdlib" "$compiler" build "$fixture" \
        -o "$program" --fast --no-cache
    for workers in 1 4; do
        mode=serial
        if (( workers > 1 )); then mode=parallel; fi
        for stress in 0 1; do
            trace="$directory/array-prefix/$workers-$stress.trace"
            ABLA_GC_WORKERS=$workers ABLA_GC_STRESS=$stress ABLA_GC_TRACE=1 ABLA_MAX_SECONDS=60 \
                "$project_root/tools/run-limited.sh" "$program" "$mode" 2>"$trace"
            if (( workers > 1 )); then rg -a '^gc: parallel mark, objects by thread:' "$trace" >/dev/null; fi
        done
    done
fi

printf '%s\n' \
    'portable memory runtime: direct declarations + pressure safe points + limits + pure/host collection + census + bootstrapped global containers passed'

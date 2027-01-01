#!/usr/bin/env bash
# Default (adaptive) collection pacing under real allocation pressure, and the safe point's skip windows
# (__ablaRuntimeMemoryPressure, __ablaRuntimeHostPollRaise). Each case is built in release and --fast and run as it is (no
# stress, no growth set), then again under ABLA_GC_POLL_AUDIT=1, where every safe point a window would skip is checked
# against the pressure check and one the check would not have passed panics.
#   - tests/cases/gc-threads/adaptive.ab: three threads and main churn arrays; each build collects at least ten times,
#     stops the other threads for each collection, keeps the heap under 256 MB, abandons no stop and keeps every result.
#   - tests/cases/gc-threads/poll-window.ab (--stdlib-internals, for a raw allocation): a native charge made inside a
#     window is collected at the next safe point, a thread spinning without allocating parks for each of ten stops, and
#     churned 16-byte nodes stay inside what a window allows.
#   - tests/cases/gc-threads/many.ab (--stdlib-internals, for the raw live count): 1, 4 and 64 threads that churn small blocks
#     collect about as often as one another and stay near the collector's floor.
#   - tests/cases/gc-threads/native-grant.ab (--stdlib-internals, for the credit; Linux x86-64): a thread that waits in the
#     runtime or in a C call with room for blocks taken ahead delays no other thread and leaves every count exact.
set -euo pipefail

compiler=${1:-build/ablac.bin}
[[ $compiler == /* ]] || compiler=$PWD/$compiler
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/gc-adaptive-pressure"
mkdir -p "$output_directory"

# A wall-clock limit: GNU timeout where there is one, the repository's limiter elsewhere (the Mac runners have no timeout).
limited() {
    if command -v timeout > /dev/null; then timeout 120 "$@"; else ABLA_MAX_SECONDS=120 "$project_root/tools/run-limited.sh" "$@"; fi
}

check() {
    local name=$1 mode=$2 expected=$3 audit
    for audit in 0 1; do
        set +e
        output=$(limited env -u ABLA_GC_STRESS -u ABLA_GC_GROWTH ABLA_GC_POLL_AUDIT=$audit "$output_directory/$name-$mode" 2>&1)
        status=$?
        set -e
        [[ $status -eq 42 && $output == "$expected" ]] ||
            { echo "gc adaptive pressure ($name, $mode, audit $audit): exited $status: $output" >&2; exit 1; }
    done
}

for mode in release fast; do
    flags=()
    [[ $mode == fast ]] && flags=(--fast)
    "$compiler" build "$project_root/tests/cases/gc-threads/adaptive.ab" -o "$output_directory/adaptive-$mode" "${flags[@]}"
    check adaptive "$mode" 'right=true collected=true stopped=true bounded=true abandoned=0'
    "$compiler" build "$project_root/tests/cases/gc-threads/poll-window.ab" -o "$output_directory/poll-window-$mode" \
        --stdlib-internals "${flags[@]}" 2> "$output_directory/poll-window-$mode.log" ||
        { cat "$output_directory/poll-window-$mode.log" >&2; exit 1; }
    check poll-window "$mode" 'charge=true stopped=true abandoned=0 nodes=1638200'
    "$compiler" build "$project_root/tests/cases/gc-threads/many.ab" -o "$output_directory/many-$mode" \
        --stdlib-internals "${flags[@]}" 2> "$output_directory/many-$mode.log" ||
        { cat "$output_directory/many-$mode.log" >&2; exit 1; }
    for threads in 1 4 64; do
        for audit in 0 1; do
            for attempt in $(seq 1 20); do
                status=0
                output=$(limited env -u ABLA_GC_STRESS -u ABLA_GC_GROWTH ABLA_GC_POLL_AUDIT=$audit \
                    "$output_directory/many-$mode" "$threads" 2>&1) || status=$?
                [[ $status -eq 43 ]] || break
            done
            [[ $status -eq 42 ]] ||
                { echo "gc adaptive pressure (many, $mode, audit $audit): exited $status: $output" >&2; exit 1; }
        done
    done
    if [[ $(uname -s) == Linux && $(uname -m) == x86_64 ]]; then
        "$compiler" build "$project_root/tests/cases/gc-threads/native-grant.ab" -o "$output_directory/native-grant-$mode" \
            --stdlib-internals "${flags[@]}" 2> "$output_directory/native-grant-$mode.log" ||
            { cat "$output_directory/native-grant-$mode.log" >&2; exit 1; }
        for wait in wait call; do
            for audit in 0 1; do
                # 43: too slow to say whether the worker waited for the other thread, so that one waits longer.
                for milliseconds in 2000 20000; do
                    status=0
                    output=$(limited env -u ABLA_GC_STRESS -u ABLA_GC_GROWTH ABLA_GC_POLL_AUDIT=$audit \
                        "$output_directory/native-grant-$mode" "$wait" "$milliseconds" 2>&1) || status=$?
                    [[ $status -eq 43 ]] || break
                done
                [[ $status -eq 42 ]] ||
                    { echo "gc adaptive pressure (native-grant $wait, $mode, audit $audit): exited $status: $output" >&2; exit 1; }
            done
        done
        "$compiler" build "$project_root/tests/cases/gc-threads/native-cache-credit.ab" \
            -o "$output_directory/native-cache-credit-$mode" --stdlib-internals "${flags[@]}" \
            2> "$output_directory/native-cache-credit-$mode.log" ||
            { cat "$output_directory/native-cache-credit-$mode.log" >&2; exit 1; }
        status=0
        limited env ABLA_GC_POLL_AUDIT=0 "$output_directory/native-cache-credit-$mode" || status=$?
        if [[ $status == 77 ]]; then
            echo "native cache credit ($mode): skipped, kernel did not provide a wipe-on-fork marker"
        elif [[ $status != 42 ]]; then
            echo "native cache credit ($mode): expected 42, exited $status" >&2
            exit 1
        else
            echo "native cache credit ($mode): pressure, traffic and clean/dirty raw fork passed"
        fi
    fi
done
echo "gc adaptive pressure: threads under the default pacing collect, stop for each collection and stay bounded; native charges and stops end a skip window, and the audit finds no skipped safe point the check would not have passed"

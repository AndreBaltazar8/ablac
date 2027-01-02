#!/usr/bin/env bash
# Stop-the-world collection (#811): threads that allocate while the collector runs, and a thread held at a collection
# point while another collects. Each program is built once and run as it is, with a small collection growth and under
# ABLA_GC_STRESS=1 (every safe point collects, and what is freed is poisoned); each must exit 42, and the churn must
# have stopped threads (ABLA_GC_TRACE=1 says so on standard error). `blocked` keeps a thread in a sleep while another
# collects twenty times: none may be abandoned. `waiting` does the same with a thread waiting on the runtime's own
# condition (a transaction's retry) and `lock-wait` with one waiting for a Mutex another holds; both used to count as running.
# `regions` has threads that are mostly in short regions: collections wait for them instead of giving up.
# `census` counts the heap (memoryCensus) while other threads make objects, take censuses, sleep and loop; it also runs on one
# CPU, where a thread is most often interrupted between an object's allocation and its first store. `census-fork` does it in
# forked children (Linux).
# `fair`: threads that collect in a loop leave others time to work and to freeze values.
# `given-up`: an explicit collection does not wait out the pause after a stop that was given up when no other thread runs.
# `manual-bare` is a manual program with threads and no growth call.
# `region-pages` (--stdlib-internals; release and --fast) has threads place blocks in their regions without the heap lock: nested and
# large regions, all of a memory limit used while others hold room, frees by another thread, regions left by a panic, a suspend or their thread's
# end, forks, and regions a thread keeps for the next one, also across C calls.
# `thread-closure`: what a thread captured lives as long as the thread runs, with a handle or without one, in a program and a library.
# tools/test-gc-runs.sh has the blocks that threads take in whole batches.
set -euo pipefail

compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$project_root"
output_directory=build/gc-threads
rm -rf "$output_directory"
mkdir -p "$output_directory"

# A wall-clock limit: GNU timeout where there is one, the repository's limiter elsewhere (the Mac runners have no timeout).
limited() {
    if command -v timeout > /dev/null; then tools/run-with-thread-state.sh 120 "$@"; else ABLA_MAX_SECONDS=120 tools/run-limited.sh "$@"; fi
}

fail() { echo "gc threads: $*" >&2; exit 1; }

for name in churn hold stale-claim manual manual-bare blocked waiting lock-wait hammer echo census regions; do
    "$compiler" build "tests/cases/gc-threads/$name.ab" -o "$output_directory/$name" --fast --no-cache \
        || fail "$name did not build"
done

for name in churn hold stale-claim manual manual-bare blocked waiting lock-wait hammer echo census; do
    # echo raced one run in two before the fix: run it several times.
    repeat=1; [[ $name == echo ]] && repeat=6
    for mode in "ABLA_GC_GROWTH=1048576" "ABLA_GC_STRESS=1"; do
      for ((round = 0; round < repeat; round++)); do
        status=0
        ( export "$mode" ABLA_GC_TRACE=1; limited "$output_directory/$name" ) \
            > "$output_directory/$name.out" 2> "$output_directory/$name.err" < /dev/null || status=$?
        [[ $status -eq 42 ]] || { cat "$output_directory/$name.out" "$output_directory/$name.err" >&2; fail "$name under $mode: status $status"; }
        if [[ $name == churn ]]; then
            grep -q '^gc: stopped [1-9] thread' "$output_directory/$name.err" \
                || fail "churn under $mode: no collection stopped another thread"
        fi
      done
    done
done
# Not under stress, where each of its safe points would collect. A thread the system pauses inside a region is given up on, so
# on an overloaded machine a run can have more stops given up than collections (exit 1): one of five must do better. Without
# the wait none does, loaded or idle. Any other status is a failure at once.
for growth in "" 1048576; do
    for attempt in 1 2 3 4 5; do
        status=0
        ( [[ -z $growth ]] || export ABLA_GC_GROWTH=$growth; limited "$output_directory/regions" ) \
            > "$output_directory/regions.out" 2>&1 < /dev/null || status=$?
        [[ $status -eq 1 ]] || break
    done
    [[ $status -eq 42 ]] || { cat "$output_directory/regions.out" >&2; fail "regions with growth '${growth:-default}': status $status"; }
done
# `given-up`: with open regions left alone a thread in one is late for certain, so the stop is given up.
"$compiler" build tests/cases/gc-threads/given-up.ab -o "$output_directory/given-up" --fast --no-cache || fail "given-up did not build"
for mode in "ABLA_GC_GROWTH=1048576" "ABLA_GC_STRESS=1"; do
    status=0
    ( export "$mode" ABLA_GC_REGIONS=0; limited "$output_directory/given-up" ) > "$output_directory/given-up.out" 2>&1 < /dev/null || status=$?
    [[ $status -eq 42 ]] || { cat "$output_directory/given-up.out" >&2; fail "given-up under $mode: status $status"; }
done
"$compiler" build tests/cases/gc-threads/fair.ab -o "$output_directory/fair" --stdlib-internals --no-cache \
    2> "$output_directory/fair.log" || { cat "$output_directory/fair.log" >&2; fail "fair did not build"; }
# Under stress collections don't wait for each other, so there only the freeze's own wait for its turn helps it.
for case in "0 work 1" "0 work 2" "0 freeze 3" "1 freeze 1" "1 freeze 2"; do
    status=0
    ( export ABLA_GC_STRESS=${case%% *}; limited "$output_directory/fair" ${case#* } ) > "$output_directory/fair.out" 2>&1 < /dev/null || status=$?
    [[ $status -eq 42 ]] || { cat "$output_directory/fair.out" >&2; fail "fair $case: status $status"; }
done
for mode in release fast; do
    flags=(); [[ $mode == fast ]] && flags=(--fast)
    "$compiler" build tests/cases/gc-threads/region-pages.ab -o "$output_directory/region-pages-$mode" --stdlib-internals --no-cache \
        ${flags[@]+"${flags[@]}"} 2> "$output_directory/region-pages-$mode.log" || { cat "$output_directory/region-pages-$mode.log" >&2; fail "region-pages did not build"; }
    for case in "churn 1" "churn 4" "limit 1" "limit 4" "limit 16" "race 3" "fork 4" "ends 4" "leave 1" \
        "keep 1" "own 1" "idle 4" "many 1" "calls 4" "pace 1" "pace 4" "window 1" "churn 2"; do
        # Children of a fork go on only where the kernel says that they are one.
        [[ $case == fork* && $(uname -s) != Linux ]] && continue
        for setting in "ABLA_GC_POLL_AUDIT=1" "ABLA_GC_POISON=1" "ABLA_GC_STRESS=1"; do
            status=0
            read -ra arguments <<< "$case"
            ( export "$setting"; limited "$output_directory/region-pages-$mode" "${arguments[@]}" ) \
                > "$output_directory/region-pages.out" 2>&1 < /dev/null || status=$?
            [[ $status -eq 42 ]] || { cat "$output_directory/region-pages.out" >&2; fail "region-pages $case ($mode) under $setting: status $status"; }
        done
    done
done
# One long run of stops, 90,000 and more, with all the threads' states after 120 s: a busy machine with few processors needs minutes for it.
status=0
started=$SECONDS
if command -v timeout > /dev/null; then long=(tools/run-with-thread-state.sh 120,400); else long=(env ABLA_MAX_SECONDS=400 tools/run-limited.sh); fi
( export ABLA_GC_STRESS=1; "${long[@]}" "$output_directory/region-pages-fast" pace 4 20000 ) > "$output_directory/region-pages.out" 2>&1 < /dev/null || status=$?
if [[ $status -ne 42 || $((SECONDS - started)) -ge 120 ]]; then cat "$output_directory/region-pages.out"; fi
echo "region-pages pace 4 with 20,000 rounds: status $status after $((SECONDS - started)) s"
[[ $status -eq 42 ]] || fail "region-pages pace 4 with 20,000 rounds (fast) under ABLA_GC_STRESS=1: status $status"
for mode in release fast; do
    "$compiler" build tests/cases/gc-threads/thread-closure.ab -o "$output_directory/thread-closure" $([[ $mode == release ]] || echo --fast) --stdlib-internals --no-cache \
        2> "$output_directory/thread-closure.log" || { cat "$output_directory/thread-closure.log" >&2; fail "thread-closure did not build"; }
    for case in dropped kept joined nested many early tasks forking refused panicking; do
        # A child is told from its parent, and address space is limited, only on Linux.
        [[ $case != forking && $case != refused || $(uname -s) == Linux ]] || continue
        expected=42; [[ $case != panicking ]] || expected=101
        for setting in ABLA_GC_STRESS=0 ABLA_GC_STRESS=1 ABLA_GC_WORKERS=4; do
            rounds=20000; [[ $setting != ABLA_GC_STRESS=1 ]] || rounds=400
            status=0
            ( ulimit -c 0; export "$setting"; limited "$output_directory/thread-closure" "$case" "$rounds" ) \
                > "$output_directory/thread-closure.out" 2>&1 < /dev/null || status=$?
            [[ $status -eq $expected ]] || { cat "$output_directory/thread-closure.out" >&2; fail "thread-closure $case $mode under $setting: status $status"; }
        done
    done
done
if [[ "$(uname -sm)" == "Linux x86_64" ]]; then
    "$compiler" build tests/cases/gc-threads/thread-closure-library.ab --emit shared-library -o "$output_directory/thread-closure.so" --no-cache \
        2> "$output_directory/library.log" || { cat "$output_directory/library.log" >&2; fail "the library did not build"; }
    clang tests/cases/android-run/driver.c -o "$output_directory/driver" -ldl -lpthread -Wl,--export-dynamic || fail "the driver did not build"
    status=0
    limited "$output_directory/driver" "$PWD/$output_directory/thread-closure.so" abla_run_library 4 > "$output_directory/library.out" 2>&1 < /dev/null || status=$?
    [[ $status -eq 0 ]] || { cat "$output_directory/library.out" >&2; fail "threads of a library: status $status"; }
fi
if [[ $(uname -s) == Linux ]]; then
    "$compiler" build tests/cases/gc-threads/census-fork.ab -o "$output_directory/census-fork" --fast --no-cache \
        || fail "census-fork did not build"
    cpu=$(awk '/^Cpus_allowed_list:/ { split($2, part, /[-,]/); print part[1] }' /proc/self/status)
    for name in census census census-fork; do
        status=0
        limited taskset -c "$cpu" "$output_directory/$name" > "$output_directory/$name.out" 2>&1 < /dev/null || status=$?
        [[ $status -eq 42 ]] || { cat "$output_directory/$name.out" >&2; fail "$name on one CPU: status $status"; }
    done
fi
echo "gc threads: threads stop at safe points for a collection, a held thread's roots survive it, under growth and stress"

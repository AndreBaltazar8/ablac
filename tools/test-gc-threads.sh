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
# `manual-bare` is a manual program with threads and no growth call.
# `region-pages` (--stdlib-internals; release and --fast) has threads place blocks in their regions without the heap lock: nested and
# large regions, all of a memory limit used while others hold room, frees by another thread, regions left by a panic, a suspend or their thread's
# end, forks, and regions a thread keeps for the next one, also across C calls.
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
    if command -v timeout > /dev/null; then timeout 120 "$@"; else ABLA_MAX_SECONDS=120 tools/run-limited.sh "$@"; fi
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
if [[ $(uname -sm) == "Linux x86_64" ]]; then
    "$compiler" build tests/cases/gc-threads/runs-open.ab -o "$output_directory/runs-open" --stdlib-internals --no-cache \
        2> "$output_directory/runs-open.log" || { cat "$output_directory/runs-open.log" >&2; fail "runs-open did not build"; }
    for layout in 1 10; do
        status=0
        ( export ABLA_GC_RUNS=1; limited "$output_directory/runs-open" "$layout" ) > "$output_directory/runs-open.out" 2>&1 < /dev/null || status=$?
        [[ $status -eq 42 ]] || { cat "$output_directory/runs-open.out" >&2; fail "runs-open $layout: status $status"; }
    done
    "$compiler" build tests/cases/gc-threads/runs-walk.ab -o "$output_directory/runs-walk" --stdlib-internals --no-cache \
        2> "$output_directory/runs-walk.log" || { cat "$output_directory/runs-walk.log" >&2; fail "runs-walk did not build"; }
    for runs in 1 0; do
        for case in census locate forked shared freeze; do
            for setting in "ABLA_GC_POLL_AUDIT=1" "ABLA_GC_POISON=1" "ABLA_GC_STRESS=1"; do
                status=0
                ( export "$setting" ABLA_GC_RUNS=$runs; limited "$output_directory/runs-walk" "$case" ) \
                    > "$output_directory/runs-walk.out" 2>&1 < /dev/null || status=$?
                [[ $status -eq 42 ]] || { cat "$output_directory/runs-walk.out" >&2; fail "runs-walk $case, runs $runs, under $setting: status $status"; }
            done
        done
    done
    "$compiler" build tests/cases/gc-threads/runs-checkpoint.ab -o "$output_directory/runs-checkpoint" --stdlib-internals --no-cache \
        2> "$output_directory/runs-checkpoint.log" || { cat "$output_directory/runs-checkpoint.log" >&2; fail "runs-checkpoint did not build"; }
    for runs in 1 0; do
        for case in reset rope grow other retag; do
            for setting in "ABLA_GC_POLL_AUDIT=1" "ABLA_GC_POISON=1" "ABLA_GC_STRESS=1"; do
                status=0
                ( export "$setting" ABLA_GC_RUNS=$runs; limited "$output_directory/runs-checkpoint" "$case" ) \
                    > "$output_directory/runs-checkpoint.out" 2>&1 < /dev/null || status=$?
                [[ $status -eq 42 ]] || { cat "$output_directory/runs-checkpoint.out" >&2; fail "runs-checkpoint $case, runs $runs, under $setting: status $status"; }
            done
        done
    done
    "$compiler" build tests/cases/gc-threads/runs-limit.ab -o "$output_directory/runs-limit" --stdlib-internals --no-cache \
        2> "$output_directory/runs-limit.log" || { cat "$output_directory/runs-limit.log" >&2; fail "runs-limit did not build"; }
    for runs in 1 0; do
        for case in freed lower small held emptied fork; do
            for setting in "ABLA_GC_POLL_AUDIT=1" "ABLA_GC_POISON=1" "ABLA_GC_STRESS=1"; do
                status=0
                ( export "$setting" ABLA_GC_RUNS=$runs; limited "$output_directory/runs-limit" "$case" ) \
                    > "$output_directory/runs-limit.out" 2>&1 < /dev/null || status=$?
                [[ $status -eq 42 ]] || { cat "$output_directory/runs-limit.out" >&2; fail "runs-limit $case, runs $runs, under $setting: status $status"; }
            done
        done
    done
fi
if [[ $(uname -sm) == "Linux x86_64" ]]; then
    "$compiler" build tests/cases/gc-threads/runs-free.ab -o "$output_directory/runs-free" --stdlib-internals --no-cache \
        2> "$output_directory/runs-free.log" || { cat "$output_directory/runs-free.log" >&2; fail "runs-free did not build"; }
    for case in adopt foreign native inside twice; do
        # A free that must trap ends the program with SIGILL (128 + 4).
        expected=42; [[ $case != inside && $case != twice ]] || expected=132
        for setting in "ABLA_GC_POLL_AUDIT=1" "ABLA_GC_POISON=1" "ABLA_GC_STRESS=1"; do
            status=0
            ( ulimit -c 0; export "$setting" ABLA_GC_RUNS=1; limited "$output_directory/runs-free" "$case" ) \
                > "$output_directory/runs-free.out" 2>&1 < /dev/null || status=$?
            [[ $status -eq $expected ]] || { cat "$output_directory/runs-free.out" >&2; fail "runs-free $case under $setting: status $status"; }
        done
    done
fi
if [[ $(uname -sm) == "Linux x86_64" ]]; then
    "$compiler" build tests/cases/gc-threads/runs-give.ab -o "$output_directory/runs-give" --stdlib-internals --no-cache \
        2> "$output_directory/runs-give.log" || { cat "$output_directory/runs-give.log" >&2; fail "runs-give did not build"; }
    for case in sizes second swing release kept buffers threads fork; do
        for setting in "ABLA_GC_POLL_AUDIT=1" "ABLA_GC_STRESS=1"; do
            [[ $case != swing || $setting != ABLA_GC_STRESS=1 ]] || continue
            status=0
            ( export "$setting" ABLA_GC_RUNS=1; limited "$output_directory/runs-give" "$case" ) \
                > "$output_directory/runs-give.out" 2>&1 < /dev/null || status=$?
            [[ $status -eq 42 ]] || { cat "$output_directory/runs-give.out" >&2; fail "runs-give $case under $setting: status $status"; }
        done
    done
fi
# A frozen value made while free runs wait to be given back is held until its maker has it.
if [[ $(uname -sm) == "Linux x86_64" ]]; then
    "$compiler" build tests/cases/gc-threads/runs-freeze.ab -o "$output_directory/runs-freeze" --stdlib-internals --no-cache \
        2> "$output_directory/runs-freeze.log" || { cat "$output_directory/runs-freeze.log" >&2; fail "runs-freeze did not build"; }
    for case in set plain; do
        for setting in "ABLA_GC_RUNS=1" "ABLA_GC_RUNS=1 ABLA_GC_WORKERS=1" "ABLA_GC_RUNS=1 ABLA_GC_POISON=1" "ABLA_GC_RUNS=0"; do
            status=0
            read -ra exports <<< "$setting"
            ( export "${exports[@]}"; limited "$output_directory/runs-freeze" "$case" 1000 ) > "$output_directory/runs-freeze.out" 2>&1 < /dev/null || status=$?
            [[ $status -eq 42 ]] || { cat "$output_directory/runs-freeze.out" >&2; fail "runs-freeze $case under $setting: status $status"; }
        done
    done
fi
# A thread stopped while it lets a census go first keeps what only its caller holds.
for mode in "" --fast; do
    "$compiler" build tests/cases/gc-threads/give-way.ab $mode -o "$output_directory/give-way" --no-cache || fail "give-way did not build"
    for runs in 0 1; do
        status=0
        ( export ABLA_GC_STRESS=1 ABLA_GC_POISON=1 ABLA_GC_RUNS=$runs; limited "$output_directory/give-way" ) \
            > "$output_directory/give-way.out" 2>&1 < /dev/null || status=$?
        [[ $status -eq 42 ]] || { cat "$output_directory/give-way.out" >&2; fail "give-way $mode, runs $runs: status $status"; }
    done
done
# Random work against a model, with threads that own whole batches of blocks (ABLA_GC_RUNS=1, for now off by default) and without.
"$compiler" build tests/cases/gc-threads/runs.ab -o "$output_directory/runs" --stdlib-internals --no-cache \
    2> "$output_directory/runs.log" || { cat "$output_directory/runs.log" >&2; fail "runs did not build"; }
for runs in 1 0; do
    for setting in "ABLA_GC_POLL_AUDIT=1" "ABLA_GC_POISON=1" "ABLA_GC_STRESS=1" "ABLA_GC_WORKERS=4"; do
        for seed in 1 2 3; do
            status=0
            ( export "$setting" ABLA_GC_RUNS=$runs; limited "$output_directory/runs" "$seed" 4 400 3 ) \
                > "$output_directory/runs.out" 2>&1 < /dev/null || status=$?
            [[ $status -eq 42 ]] || { cat "$output_directory/runs.out" >&2; fail "runs $runs, seed $seed under $setting: status $status"; }
            # Batches exist only on Linux x86-64: there the switch must have made some, and none without it.
            [[ $(uname -sm) != "Linux x86_64" ]] || grep -q " runs $([[ $runs == 1 ]] && echo '[1-9]' || echo '0 ')" "$output_directory/runs.out" \
                || { cat "$output_directory/runs.out" >&2; fail "runs $runs, seed $seed: the switch had no effect"; }
        done
    done
done
"$compiler" build tests/cases/gc-threads/runs.ab -o "$output_directory/runs-fast" --fast --stdlib-internals --no-cache \
    2> "$output_directory/runs-fast.log" || { cat "$output_directory/runs-fast.log" >&2; fail "runs did not build with --fast"; }
for setting in "ABLA_GC_POLL_AUDIT=1" "ABLA_GC_POISON=1" "ABLA_GC_STRESS=1"; do
    status=0
    ( export "$setting" ABLA_GC_RUNS=1; limited "$output_directory/runs-fast" 4 4 400 3 ) > "$output_directory/runs.out" 2>&1 < /dev/null || status=$?
    [[ $status -eq 42 ]] || { cat "$output_directory/runs.out" >&2; fail "runs built with --fast, under $setting: status $status"; }
done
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

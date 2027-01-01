#!/usr/bin/env bash
# Small blocks that threads take in whole batches (runs, ABLA_GC_RUNS; only Linux x86-64 has them): open batches at a collection, the
# heap's walks, checkpoints, a memory limit, frees, memory given back, batches no longer used, a freeze, and random work against a
# model, with runs and without. `give-way`: a thread stopped while it lets a census go first. The programs are in tests/cases/gc-threads.
set -euo pipefail

compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$project_root"
output_directory=build/gc-runs
rm -rf "$output_directory"
mkdir -p "$output_directory"

# A wall-clock limit: GNU timeout where there is one, the repository's limiter elsewhere (the Mac runners have no timeout).
limited() {
    if command -v timeout > /dev/null; then timeout 120 "$@"; else ABLA_MAX_SECONDS=120 tools/run-limited.sh "$@"; fi
}

fail() { echo "gc runs: $*" >&2; exit 1; }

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
# Blocks freed by hand are used again without a collection, whoever frees them, and a second free is noticed meanwhile.
if [[ $(uname -sm) == "Linux x86_64" ]]; then
    "$compiler" build tests/cases/gc-threads/runs-return.ab -o "$output_directory/runs-return" --stdlib-internals --no-cache \
        2> "$output_directory/runs-return.log" || { cat "$output_directory/runs-return.log" >&2; fail "runs-return did not build"; }
    for case in own foreign sizes ended swept crowd twice; do
        for setting in "ABLA_GC_WORKERS=4" "ABLA_GC_POLL_AUDIT=1" "ABLA_GC_POISON=1" "ABLA_GC_STRESS=1"; do
            [[ $case == twice && $setting != ABLA_GC_WORKERS=4 ]] && continue
            expected=42; [[ $case != twice ]] || expected=132
            # The checks at every stop take most of the time.
            count=300000; [[ $setting == ABLA_GC_WORKERS=4 ]] || count=60000
            status=0
            ( ulimit -c 0; export "$setting" ABLA_GC_RUNS=1; limited "$output_directory/runs-return" "$case" "$count" ) \
                > "$output_directory/runs-return.out" 2>&1 < /dev/null || status=$?
            [[ $status -eq $expected ]] || { cat "$output_directory/runs-return.out" >&2; fail "runs-return $case under $setting: status $status"; }
        done
    done
fi
# A collection takes the batches that a thread no longer uses, whatever the thread does meanwhile, and leaves the used ones.
if [[ $(uname -sm) == "Linux x86_64" ]]; then
    "$compiler" build tests/cases/gc-threads/runs-idle.ab -o "$output_directory/runs-idle" --stdlib-internals --no-cache \
        2> "$output_directory/runs-idle.log" || { cat "$output_directory/runs-idle.log" >&2; fail "runs-idle did not build"; }
    for case in resume used ending signal; do
        for setting in "ABLA_GC_POLL_AUDIT=1" "ABLA_GC_POISON=1" "ABLA_GC_STRESS=1" "ABLA_GC_WORKERS=4"; do
            status=0
            arguments=("$case"); [[ $setting != ABLA_GC_STRESS=1 ]] || arguments+=(stress)
            ( export "$setting" ABLA_GC_RUNS=1; limited "$output_directory/runs-idle" "${arguments[@]}" ) \
                > "$output_directory/runs-idle.out" 2>&1 < /dev/null || status=$?
            [[ $status -eq 42 ]] || { cat "$output_directory/runs-idle.out" >&2; fail "runs-idle $case under $setting: status $status"; }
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
# Random work against a model, with threads that own whole batches of blocks and without (ABLA_GC_RUNS=0).
"$compiler" build tests/cases/gc-threads/runs.ab -o "$output_directory/runs" --stdlib-internals --no-cache \
    2> "$output_directory/runs.log" || { cat "$output_directory/runs.log" >&2; fail "runs did not build"; }
for runs in 1 0; do
    for setting in "ABLA_GC_POLL_AUDIT=1" "ABLA_GC_POISON=1" "ABLA_GC_STRESS=1" "ABLA_GC_WORKERS=4"; do
        for seed in 1 2 3; do
            status=0
            # They are on by default: the first seed leaves the switch alone.
            ( export "$setting" ABLA_GC_RUNS=$runs; [[ $runs$seed != 11 ]] || unset ABLA_GC_RUNS; limited "$output_directory/runs" "$seed" 4 400 3 ) \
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
echo "gc runs: batches that threads own agree with the model, and survive limits, checkpoints, freezes and forks"

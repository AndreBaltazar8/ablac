#!/usr/bin/env bash
# A thread in a C call counts as stopped, so another thread's collections neither wait for it nor are given up
# (tests/cases/native-calls-stopped, with C functions from its probe.c): C called by name, by address and inside the runtime's own
# bracket; C that calls back by address and by an exported name; addresses only the call holds, or only a structure it reads; a longjmp and a contained panic past
# frames; threads that C ends by pthread_exit and pthread_cancel; a fork, a signal handler and errno in C. Plain, with ABLA_GC_POISON=1 (a collection overwrites what it
# frees) and with ABLA_GC_STRESS=1 (a collection at every safe point), release and --fast.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
case $(uname -s) in Linux|Darwin) ;; *) echo 'native calls stopped: Linux and macOS only'; exit 0 ;; esac
project=tests/cases/native-calls-stopped
out="$root/build/native-calls-stopped"
rm -rf "$out"
mkdir -p "$out"
clang -O1 -fPIC -c "$project/probe.c" -o "$out/probe.o"
llvm-ar rcs "$out/libabla_calls_probe.a" "$out/probe.o"
cases=(name inside address callback arguments structure jump fork errno signal exported contained regions thread-exit)
limited() {
    if command -v timeout > /dev/null; then timeout 400 "$@"; else ABLA_MAX_SECONDS=400 "$root/tools/run-limited.sh" "$@"; fi
}
runs=0
# The guard of threads that C ends hangs on a weak reference to the C library: one that does not resolve drops it without an error. So
# each way to link or run a program has to show that it is there (tests/cases/thread-end-guard, without a manifest: `ablac run` compiles
# it in memory). The static compiler has no C library in memory: there C has no pthread_exit to end a thread with, and the program is refused.
hosted_runs=0
guarded() {
    local way=$1 status=0
    shift
    limited "$@" > "$out/guard.txt" 2> "$out/guard.err" || status=$?
    [[ $status -eq 0 && $(< "$out/guard.txt") == 'thread end guard: registered' ]] ||
        { cat "$out/guard.err" >&2; echo "native calls stopped (guard, $way): status $status: $(< "$out/guard.txt")" >&2; exit 1; }
}
guard=tests/cases/thread-end-guard/main.ab
for flag in '' --o1 --fast; do
    "$compiler" build "$guard" -o "$out/guard$flag" --no-cache $flag > "$out/guard.log" 2>&1 ||
        { cat "$out/guard.log" >&2; echo "native calls stopped: the guard program did not build $flag" >&2; exit 1; }
    guarded "build $flag" "$out/guard$flag"
    limited "$compiler" run $flag "$guard" > "$out/guard-run.txt" 2>&1 || true
    if grep -qF 'Symbols not found: [ pthread_exit ]' "$out/guard-run.txt"; then continue; fi
    guarded "run $flag" "$compiler" run $flag "$guard"
    hosted_runs=$((hosted_runs + 1))
done
for mode in release fast; do
    flags=(--no-cache)
    [[ $mode == fast ]] && flags+=(--fast)
    LIBRARY_PATH="$out${LIBRARY_PATH:+:$LIBRARY_PATH}" "$compiler" build --project "$project" -o "$out/$mode" "${flags[@]}" \
        > "$out/$mode.log" 2>&1 || { cat "$out/$mode.log" >&2; echo "native calls stopped: $mode did not build" >&2; exit 1; }
    for variant in ABLA_GC_X=0 ABLA_GC_POISON=1 ABLA_GC_STRESS=1; do
        length=full
        [[ $variant != ABLA_GC_STRESS=1 ]] || length=short
        # The cases mostly wait: four at a time.
        for ((first = 0; first < ${#cases[@]}; first += 4)); do
            group=("${cases[@]:first:4}")
            pids=()
            for name in "${group[@]}"; do
                limited env "$variant" "$out/$mode" "$name" "$length" > "$out/$mode-$variant-$name.txt" 2>&1 &
                pids+=($!)
            done
            for index in "${!group[@]}"; do
                status=0
                wait "${pids[index]}" || status=$?
                result=$(< "$out/$mode-$variant-${group[index]}.txt")
                [[ $status -eq 0 && $result == "native calls stopped ok: ${group[index]}" ]] ||
                    { echo "native calls stopped (${group[index]}, $mode, $variant): status $status: ${result:0:600}" >&2; exit 1; }
                runs=$((runs + 1))
            done
        done
    done
done
echo "native calls stopped: $runs runs of ${#cases[@]} cases collect while a thread is in C and keep what it holds; the guard is there in 3 builds and $hosted_runs runs in memory"

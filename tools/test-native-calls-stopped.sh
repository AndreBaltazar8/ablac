#!/usr/bin/env bash
# A thread in a C call counts as stopped, so another thread's collections neither wait for it nor are given up
# (tests/cases/native-calls-stopped, with C functions from its probe.c): C called by name, by address and inside the runtime's own
# bracket; C that calls back by address and by an exported name; addresses only the call holds, or only a structure it reads; a longjmp and a contained panic past
# frames; a thread that C ends; a fork, a signal handler and errno in C. Plain, with ABLA_GC_POISON=1 (a collection overwrites what it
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
cases=(name inside address callback arguments structure jump fork errno signal exported contained regions)
# Whether a thread has ended can only be asked on Linux; a Mac program whose C code ends a thread is not covered.
[[ $(uname -s) != Linux ]] || cases+=(thread-exit)
limited() {
    if command -v timeout > /dev/null; then timeout 400 "$@"; else ABLA_MAX_SECONDS=400 "$root/tools/run-limited.sh" "$@"; fi
}
runs=0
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
echo "native calls stopped: $runs runs of ${#cases[@]} cases collect while a thread is in C and keep what it holds"

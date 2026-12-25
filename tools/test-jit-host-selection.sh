#!/usr/bin/env bash
# `ablac run` (the in-process JIT) runs a pure program, a portable raw-syscall
# one and one that selects a host capability. The JIT resolves host functions
# from the compiler process itself; no host adapter library is built for it
# (the C adapter went with the C runtime).
set -euo pipefail

if [[ $# -ne 1 ]]; then
    printf 'usage: %s <self-hosted-compiler>\n' "$0" >&2
    exit 2
fi
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
compiler=$1
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
cd "$project_root"
# modules/filesystem works in build/filesystem-test under its working
# directory, as test-self-hosted's native-filesystem does from the project
# root at the same time: these run in a directory of their own, which sees
# the project's tests (modules/host-runtime reads one).
work="$project_root/build/jit-host-selection"
rm -rf "$work"
mkdir -p "$work"
ln -s "$project_root/tests" "$work/tests"

for program in bootstrap/block modules/filesystem modules/host-runtime; do
    before=$(find build "$work/build" -maxdepth 1 \( -name '*.so' -o -name '*.dylib' \) 2>/dev/null | sort || true)
    set +e
    (cd "$work" && ABLA_MAX_MEMORY_MB=768 ABLA_MAX_SECONDS=60 \
        "$project_root/tools/run-limited.sh" "$compiler" run --jit \
        "$project_root/tests/cases/$program.ab")
    status=$?
    set -e
    [[ $status -eq 42 ]] || {
        printf 'run --jit %s: exit %s\n' "$program" "$status" >&2
        exit 1
    }
    after=$(find build "$work/build" -maxdepth 1 \( -name '*.so' -o -name '*.dylib' \) 2>/dev/null | sort || true)
    [[ $after == "$before" ]] || exit 1
done
printf '%s\n' \
    'JIT host resolution: pure, portable-raw and host-capability programs ran in process, no adapter built'

# A thread the program leaves running ends with the process, as in a built program: its code and arguments stay until
# then (unloading them after main crashed such a run).
cat > "$work/threads.ab" <<'AB'
import "abla/io"
import "abla/process/arguments"
fun main {
    thread { 3 }
    thread { while (true) { if (processArgument(0) != "hello") eprintln("wrong argument") } }
}
AB
for mode in --live --no-live; do
    for _ in 1 2 3 4 5; do
        status=0
        "$compiler" run --fast "$mode" "$work/threads.ab" -- hello > "$work/threads.log" 2>&1 || status=$?
        if [[ $status != 0 || -s $work/threads.log ]]; then
            printf 'jit host selection: %s with threads left running exited %s\n' "$mode" "$status" >&2
            cat "$work/threads.log" >&2
            exit 1
        fi
    done
done
printf 'jit host selection: threads left running at the end of main passed\n'

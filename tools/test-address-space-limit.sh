#!/usr/bin/env bash
# When LLVM cannot get address space under the process limit (ulimit -v; ABLA_MAX_MEMORY_MB through the launcher) the compiler says so
# and which settings change it, instead of ending with "terminate called after throwing an instance of 'std::bad_alloc'" and an abort
# (src/address_space_handler.ab). A self-build runs under limits near the peak of its LLVM work; the first that stops in LLVM is checked.
set -euo pipefail

compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$project_root/build/address-space-limit"
rm -rf -- "$out"
mkdir -p "$out"
fail() { echo "address space limit: $*" >&2; exit 1; }

if [[ $(uname -s) != Linux ]]; then
    echo "address space limit: skipped (Linux only: the limit is ulimit -v)"
    exit 0
fi

stopped_in_llvm=0
for limit in 1536 1408 1280 1152; do
    log="$out/limit-$limit.log"
    status=0
    ABLA_COMPILER_PAYLOAD=$compiler ABLA_MAX_MEMORY_MB=$limit ABLA_MAX_SECONDS=300 \
        "$project_root/tools/run-limited-compiler.sh" build "$project_root/src/orc_main.ab" -o "$out/self-$limit" --no-cache \
        > "$log" 2>&1 || status=$?
    if (( status == 0 )); then
        rm -f -- "$out/self-$limit"
        continue
    fi
    if grep -q "panic: out of memory" "$log"; then
        continue
    fi
    # A stop in LLVM: no std::bad_alloc abort, a message that names the limit and the jobs, status 1.
    if grep -q "bad_alloc\|terminate called" "$log"; then
        cat "$log" >&2
        fail "the build at $limit MiB ended with a C++ abort, not the compiler's message"
    fi
    grep -q "ran out of address space" "$log" || { cat "$log" >&2; fail "the build at $limit MiB failed (status $status) without the message"; }
    grep -q "process limit of $limit MiB" "$log" || { cat "$log" >&2; fail "the message at $limit MiB does not name the limit"; }
    grep -q "ABLA_NATIVE_JOBS" "$log" && grep -q "ABLA_CODEGEN_JOBS" "$log" || { cat "$log" >&2; fail "the message does not name the job settings"; }
    (( status == 1 )) || fail "the build at $limit MiB ended with status $status, not 1"
    stopped_in_llvm=$((stopped_in_llvm + 1))
    break
done
(( stopped_in_llvm > 0 )) || fail "no limit from 1536 to 1152 MiB stopped the build in LLVM (all passed or ran out in the compiler's own heap)"
echo "address space limit: $stopped_in_llvm limits stopped in LLVM with the message naming the limit and the job settings"

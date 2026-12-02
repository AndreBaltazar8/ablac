#!/usr/bin/env bash
# When LLVM cannot get address space under the process limit (ulimit -v; ABLA_MAX_MEMORY_MB through the launcher) the compiler says so
# and which settings change it, instead of ending with "LLVM ERROR: out of memory" or "terminate called after throwing an instance of
# 'std::bad_alloc'" and an abort (src/address_space_handler.ab). A self-build runs under limits below the peak of its LLVM work; it
# stops within seconds, and the first limit that stops in LLVM is checked. At most two limits, 30 s each.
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
for limit in 1536 1344; do
    log="$out/limit-$limit.log"
    status=0
    ABLA_COMPILER_PAYLOAD=$compiler ABLA_MAX_MEMORY_MB=$limit ABLA_MAX_SECONDS=30 \
        "$project_root/tools/run-limited-compiler.sh" build "$project_root/src/orc_main.ab" -o "$out/self-$limit" --no-cache \
        > "$log" 2>&1 || status=$?
    rm -f -- "$out/self-$limit"
    # Built, timed out, or out of memory in the compiler's own heap (its panic names the limit already): try the next limit.
    if (( status == 0 )) || grep -q "panic: out of memory" "$log"; then
        continue
    fi
    if grep -q "bad_alloc\|terminate called\|LLVM ERROR" "$log"; then
        cat "$log" >&2
        fail "the build at $limit MiB ended with a C++ or LLVM abort, not the compiler's message"
    fi
    grep -q "ran out of address space" "$log" || continue
    grep -q "process limit of $limit MiB" "$log" || { cat "$log" >&2; fail "the message at $limit MiB does not name the limit"; }
    grep -q "ABLA_NATIVE_JOBS" "$log" && grep -q "ABLA_CODEGEN_JOBS" "$log" || { cat "$log" >&2; fail "the message does not name the job settings"; }
    (( status == 1 )) || fail "the build at $limit MiB ended with status $status, not 1"
    stopped_in_llvm=1
    break
done
(( stopped_in_llvm == 1 )) || fail "neither 1536 nor 1344 MiB stopped the build in LLVM within 30 s"
echo "address space limit: the build stopped in LLVM with the message naming the limit and the job settings"

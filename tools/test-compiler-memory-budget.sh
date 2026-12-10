#!/usr/bin/env bash
# The compiler's memory budget (ABLA_MAX_MEMORY_MB, which its launcher always sets)
# stays a hard cap now that the compiler also collects by its own growth step under
# it: a build that needs more stops with the limit's panic, not some other failure.
# And it stops soon: near the cap, pressure collection doesn't run at every
# allocating call (a 64 MB budget used to keep a build collecting for over an hour).
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/compiler-memory-budget"
mkdir -p "$output_directory"
# Run with the caller's memory limits and retain SIGALRM's exit status on timeouts.
with_alarm() (
    local child timer status=0
    "$@" <&0 &
    child=$!
    set -m
    (sleep 60 && kill -ALRM "$child" 2>/dev/null) &
    timer=$!
    set +m
    wait "$child" || status=$?
    kill -TERM -- "-$timer" 2>/dev/null || true
    wait "$timer" 2>/dev/null || true
    exit "$status"
)
for megabytes in 4 16 64; do
    set +e
    ABLA_MAX_MEMORY_MB=$megabytes with_alarm \
        "$compiler" build "$project_root/src/orc_main.ab" \
        -o "$output_directory/compiler" --fast \
        > "$output_directory/build.out" 2> "$output_directory/build.err"
    status=$?
    set -e
    if [[ $status -ne 101 ]] || ! grep -Fq 'panic: memory limit exceeded' "$output_directory/build.err"; then
        echo "compiler memory budget: a build over a $megabytes MB budget exited $status (142: still running after 60 s):" >&2
        sed -n '1,20p' "$output_directory/build.err" >&2
        exit 1
    fi
done
# Below the budget, the address space running out first, as under the launcher's own limit: a message, not Illegal instruction.
set +e
(ulimit -v 400000; ABLA_MAX_MEMORY_MB=4096 with_alarm \
    "$compiler" build "$project_root/src/orc_main.ab" -o "$output_directory/compiler" --fast) \
    > "$output_directory/build.out" 2> "$output_directory/build.err"
status=$?
set -e
if [[ $status -ne 101 ]] || ! grep -Fq 'panic: out of memory' "$output_directory/build.err" || ! grep -Fq 'ABLA_MAX_MEMORY_MB' "$output_directory/build.err"; then
    echo "compiler memory budget: a build out of address space exited $status" >&2
    sed -n '1,20p' "$output_directory/build.err" >&2
    exit 1
fi
echo "compiler memory budget: builds over 4, 16 and 64 MB budgets stop with the limit's panic within 60 s"

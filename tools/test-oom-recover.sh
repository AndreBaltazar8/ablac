#!/usr/bin/env bash
# A checked export that runs out of memory (the system refuses a request of the heap) reports the panic and leaves the
# heap as it found it: the heap's lock is let go, and later calls, also from another thread, allocate and collect.
# Linux only (the limit is RLIMIT_AS on the address space).
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
if [[ $(uname -s) != Linux ]]; then
    echo "oom recover: skipped (Linux only)"
    exit 0
fi
output_directory=$project_root/build/oom-recover
cases=$project_root/tests/cases/oom-recover
mkdir -p "$output_directory"

"$compiler" build "$cases/library.ab" --emit shared-library -o "$output_directory/liboomrecover.so"
clang "$cases/caller.c" -L"$output_directory" -loomrecover \
    -Wl,-rpath,"$output_directory" -lpthread -o "$output_directory/caller"

set +e
"$output_directory/caller"
status=$?
set -e
[[ $status -eq 0 ]] || { echo "oom recover: the caller exited $status" >&2; exit 1; }

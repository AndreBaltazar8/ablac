#!/usr/bin/env bash
# The runtime heap's allocator (stdlib/abla/runtime/platform/host.ab; #806 step 5): sizes 0 to 4096 and
# large, aligned, disjoint, calloc zeroing, realloc growth and shrink, large blocks unmapped when freed,
# and four threads allocating and freeing at once; and the collector's helper freeing a batch while the program uses the heap (helper.ab).
# huge.ab: a large heap's chunks of huge pages, handed back whole or in part.
# Built release and --fast.
set -euo pipefail
compiler=${1:-build/ablac}
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
out="$project_root/build/heap-allocator"
mkdir -p "$out"
# run-limited.sh sets ulimit -v, which macOS does not honour: run the program itself there.
runner=("$project_root/tools/run-limited.sh")
[[ $(uname -s) == Darwin ]] && runner=()
for mode in release fast; do
    flags=(--no-cache)
    [[ $mode == fast ]] && flags+=(--fast)
    "$compiler" build "$project_root/tests/cases/heap-allocator/main.ab" -o "$out/main.$mode" "${flags[@]}"
    result=$(${runner[@]+"${runner[@]}"} "$out/main.$mode") || {
        echo "heap allocator ($mode): $result" >&2
        exit 1
    }
    [[ $result == 'heap allocator ok' ]] || { echo "heap allocator ($mode): '$result'" >&2; exit 1; }
    "$compiler" build "$project_root/tests/cases/heap-allocator/helper.ab" -o "$out/helper.$mode" "${flags[@]}" --stdlib-internals
    result=$(${runner[@]+"${runner[@]}"} "$out/helper.$mode") || {
        echo "heap allocator, the collector's helper ($mode): $result" >&2
        exit 1
    }
    [[ $result == 'heap helper ok' ]] || { echo "heap allocator, the collector's helper ($mode): '$result'" >&2; exit 1; }
    "$compiler" build "$project_root/tests/cases/heap-allocator/huge.ab" -o "$out/huge.$mode" "${flags[@]}"
    result=$(${runner[@]+"${runner[@]}"} "$out/huge.$mode") || {
        echo "heap allocator, huge pages ($mode): $result" >&2
        exit 1
    }
    [[ $result == 'huge pages ok' ]] || { echo "heap allocator, huge pages ($mode): '$result'" >&2; exit 1; }
    if [[ $(uname -s) == Linux ]]; then
        sed "s|@HOST_PLATFORM@|$project_root/stdlib/abla/runtime/platform/host.ab|" "$project_root/tests/cases/heap-allocator/registry.ab" > "$out/registry.ab"
        "$compiler" build "$out/registry.ab" -o "$out/registry.$mode" "${flags[@]}" --stdlib-internals
        result=$(${runner[@]+"${runner[@]}"} "$out/registry.$mode") || {
            echo "heap allocator, old registries ($mode): $result" >&2
            exit 1
        }
        [[ $result == "old registries go back" ]] || { echo "heap allocator, old registries ($mode): $result" >&2; exit 1; }
    fi
done
echo 'heap allocator ok'

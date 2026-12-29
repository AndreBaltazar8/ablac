#!/usr/bin/env bash
set -euo pipefail
# A build makes its files in a directory of its own, named after its process (<output>.tmp.<pid>.<n>/), and two builds
# of one program must still give the same bytes: no such name may reach what a build publishes (an object's file
# symbol, LLVM's source_filename, debug paths). Each route is built twice into the same output, each time by a new
# process with an empty cache, and every published file is compared. The partitioned route (ABLA_KEEP_LLVM_TEXT=1,
# cached) also has to reuse its partitions when the program is built again after one function changes.

compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
[[ $compiler == /* ]] || compiler=$project_root/$compiler
json="$project_root/tests/benchmarks/languages/abla/json.ab"
work="$project_root/build/build-same-bytes"
rm -rf "$work"
mkdir -p "$work"
cd "$work"
fail() {
    echo "build same bytes: $1" >&2
    exit 1
}
partitioned_source() {
    # Give the partitioner more than 64 boxed wrappers (32 per bucket).
    # Nullary function values keep the LLVM text below the 2 MiB limit.
    for index in $(seq 1 66); do printf 'fun f%s: int = %s\n' "$index" "$index"; done
    printf 'fun pick(i: int): () -> int = when (i) {\n'
    for index in $(seq 1 65); do printf '    %s -> f%s\n' "$index" "$index"; done
    printf '    else -> f66\n}\n'
    printf 'fun main: int {\n    var sum = %s\n    for (i in 1 until 67) sum += pick(i)()\n    sum - 2170\n}\n' "$1"
}
partitioned_source 1 > partitioned.ab

twice() { # name source environment-and-flags...
    local name=$1 source=$2 round
    shift 2
    local -a settings=() flags=()
    while (($#)); do
        case $1 in *=*) settings+=("$1") ;; *) flags+=("$1") ;; esac
        shift
    done
    for round in 1 2; do
        rm -rf out cache
        mkdir out cache
        env ${settings[@]+"${settings[@]}"} "$compiler" build "$source" -o out/app --cache-dir "$work/cache" \
            ${flags[@]+"${flags[@]}"} > "$name.$round.log" 2>&1 || fail "$name, build $round: $(cat "$name.$round.log")"
        rm -rf "$name.$round"
        cp -R out "$name.$round"
    done
    diff -r "$name.1" "$name.2" > "$name.diff" 2>&1 || fail "$name: two builds of one program differ: $(head -5 "$name.diff")"
    [[ -z $(compgen -G "out/app.tmp.*") ]] || fail "$name: left $(compgen -G "out/app.tmp.*")"
}
twice release "$json"
twice release-no-cache "$json" --no-cache
twice release-sidecar "$json" --sidecar
twice fast "$json" --fast
twice keep-text "$json" ABLA_KEEP_LLVM_TEXT=1 --fast
twice out-of-process "$json" ABLA_LLVM_OUT_OF_PROCESS=1 --fast
twice partitioned "$work/partitioned.ab" ABLA_KEEP_LLVM_TEXT=1 --fast --sidecar
# (The parts' objects are private to the build; their text stays beside the output.)
compgen -G "partitioned.1/app.o.part.*.ll" > /dev/null || fail "the partitioned build made no partitions"

# The same output again after one function changes: the unchanged partitions come from the cache.
count() { find "$work/cache" -name 'native-partition-*.o' | wc -l; }
rm -rf out cache
mkdir out cache
ABLA_KEEP_LLVM_TEXT=1 "$compiler" build partitioned.ab -o out/app --fast --cache-dir "$work/cache" > reuse.1.log 2>&1 ||
    fail "the first partitioned build: $(cat reuse.1.log)"
first=$(count)
partitioned_source 2 > partitioned.ab
ABLA_KEEP_LLVM_TEXT=1 "$compiler" build partitioned.ab -o out/app --fast --cache-dir "$work/cache" > reuse.2.log 2>&1 ||
    fail "the second partitioned build: $(cat reuse.2.log)"
added=$(($(count) - first))
((first >= 3 && added < first)) || fail "no partitions reused by a second build: $first made, then $added more"
echo "build same bytes: seven routes give the same bytes twice, and a second build reuses $((first - added)) of $first partitions"

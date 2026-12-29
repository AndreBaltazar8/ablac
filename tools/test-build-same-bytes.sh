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
# The 72-function program of tools/test-native-partition-cache.sh, with its first function's constant.
partitioned_source() {
    printf 'fun partitionFunction0(value: int): int = value + %s\n' "$1"
    for index in $(seq 1 71); do printf 'fun partitionFunction%s(value: int): int = value * %s\n' "$index" "$index"; done
    # (Each a function value, chosen in one place: a module past 2 MiB of LLVM text is not partitioned.)
    printf 'fun partitionPick(index: int): (int) -> int = when (index) {\n'
    for index in $(seq 1 70); do printf '    %s -> partitionFunction%s\n' "$index" "$index"; done
    printf '    else -> partitionFunction71\n}\n'
    printf 'fun partitionSum(value: int): int {\n    var sum = 0\n    for (index in 1 until 72) sum = sum + partitionPick(index)(value)\n    sum\n}\n'
    printf '\nfun partitionCaller(value: int): int = partitionFunction0(value) + 40\n'
    printf 'fun main: int = if (partitionSum(1) == 2556) partitionCaller(2 - %s) else 0\n' "$1"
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

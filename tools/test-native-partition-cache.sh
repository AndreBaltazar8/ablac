#!/usr/bin/env bash
# The ELF partition cache: a rebuild after an edit reuses the partitions the
# edit did not touch. Partitions hold the boxed-ABI wrappers; typed scalar
# bodies stay in the root object, so an edit to one refreshes no partition.
# Partitioning is ELF-only, so other hosts build the x86-64 Linux object.
set -euo pipefail
# (These checks read the default cache, build/.abla-cache under the working directory.)
unset ABLA_CACHE_DIR
# This exercises the text partition fallback; held native builds cache units.
# Debug locations alone push this fixture toward the 3 MiB cutoff.
export ABLA_KEEP_LLVM_TEXT=1 ABLA_DEBUG=0

compiler=${1:-build/ablac.bin}
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
[[ $compiler != */* || $compiler == /* ]] || compiler=$PWD/$compiler
directory="$project_root/build/native-partition-cache-test"
source_file="$directory/app.ab"
program="$directory/program"
# The build cache is build/.abla-cache under the working directory: the test
# builds from its own directory, so it measures (and empties) a cache no other
# build shares.
cache_directory="$directory/build/.abla-cache"
mkdir -p "$directory" "$cache_directory" || exit 1
export ABLA_SYSROOT=${ABLA_SYSROOT:-$project_root}
cd "$directory" || exit 1

native_host=0
target_flags=(--target x86_64-linux --emit object)
if [[ $(uname -s) == Linux && $(uname -m) == x86_64 ]]; then
    native_host=1
    target_flags=()
fi

# This test measures cache population, so prior runs must not turn its first
# build into a whole-object or partition hit. The cache contains generated,
# reproducible artifacts only.
find "$cache_directory" -mindepth 1 -maxdepth 1 -type f -delete || exit 1

source "$project_root/tools/partition-fixture.sh"

partition_count() {
    find "$cache_directory" -maxdepth 1 -type f \
        -name 'native-partition-x86_64-linux-llvm21-v5-*.o' | wc -l
}

partitioned_source 1 > "$source_file" || exit 1
before=$(partition_count)
"$compiler" build "$source_file" -o "$program" --fast \
    ${target_flags[@]+"${target_flags[@]}"} || exit 1
check_partition_size "$program.ll"
after_first=$(partition_count)
first_added=$((after_first - before))
[[ $first_added -ge 3 ]] || { echo "expected at least three cached partitions, got $first_added" >&2; exit 1; }

source "$project_root/tools/cache-member-recovery.sh"
parts=("$cache_directory"/native-partition-*.o)
cp "$program" "$directory/reference"
recover_partition() {
    "$compiler" build "$source_file" -o "$program" --fast "${target_flags[@]}" &&
        cmp "$directory/reference" "$program"
}
check_cache_member "${parts[0]}" "${parts[1]}" recover_partition

partitioned_source 2 > "$source_file" || exit 1
"$compiler" build "$source_file" -o "$program" --fast \
    ${target_flags[@]+"${target_flags[@]}"} || exit 1
check_partition_size "$program.ll"
after_second=$(partition_count)
second_added=$((after_second - after_first))
[[ $second_added -lt $first_added ]] || { echo "no partitions reused after edit: first=$first_added refreshed=$second_added" >&2; exit 1; }

if [[ $native_host -eq 1 ]]; then
    set +e
    "$project_root/tools/run-limited.sh" "$program"
    status=$?
    set -e
    [[ $status -eq 42 ]] || exit 1
fi

printf 'native partition cache: first=%s refreshed edit=%s; unchanged buckets reused\n' \
    "$first_added" "$second_added"

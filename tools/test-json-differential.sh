#!/usr/bin/env bash
# JSON results under mutation (tests/cases/json-differential): every input's
# parse, object-reader and array-reader outcome (codes, positions, messages,
# trees, raw slices) under six sets of limits must hash, block by block, to what
# the plain parser and readers produced when the expected output was recorded.
# On a mismatch, run the program with the argument "full" for every input's line.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cases="$project_root/tests/cases/json-differential"
output_directory="$project_root/build/json-differential"
mkdir -p "$output_directory"
check() {
    "$compiler" build "$cases/$1.ab" -o "$output_directory/$1"
    "$output_directory/$1" > "$output_directory/$1.txt"
    if ! diff -q "$cases/$2" "$output_directory/$1.txt" > /dev/null; then
        echo "json differential: $1 blocks differ from the recorded results (first inputs of each):" >&2
        diff "$cases/$2" "$output_directory/$1.txt" | grep '^>' | head -10 >&2
        exit 1
    fi
    echo "json differential: $(wc -l < "$cases/$2" | tr -d ' ') blocks of $1 results as recorded"
}
check main expected.txt
# The known-schema readers (integers, strings, nested objects and arrays).
check typed typed.expected.txt

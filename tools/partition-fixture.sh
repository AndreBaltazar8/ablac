#!/usr/bin/env bash
# Shared by the two text partition tests. After the edit main returns 42.
partitioned_source() {
    # Give the partitioner more than 64 boxed wrappers (32 per bucket).
    # Nullary function values keep the LLVM text below the 3 MiB limit.
    for index in $(seq 1 66); do printf 'fun f%s: int = %s\n' "$index" "$index"; done
    printf 'fun pick(i: int): () -> int = when (i) {\n'
    for index in $(seq 1 65); do printf '    %s -> f%s\n' "$index" "$index"; done
    printf '    else -> f66\n}\n'
    printf 'fun main: int {\n    var sum = %s\n    for (i in 1 until 67) sum += pick(i)()\n    sum - 2171\n}\n' "$1"
}

# Match the inclusive text partition cutoff in src/toolchain.ab.
check_partition_size() {
    local bytes
    bytes=$(wc -c < "$1")
    if ((bytes > 3145728)); then
        echo "the program is over the partition limit ($bytes bytes in $1)" >&2
        return 1
    fi
}

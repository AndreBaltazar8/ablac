#!/usr/bin/env bash
# ABLA_GC_STRESS=1 collects at every safe point, so a value a function fails to root
# is freed at once instead of under rare pressure. Programs that keep values across
# allocations (generators, tasks, retained strings, loop-carried roots, callbacks that
# allocate: comparators, generator and task bodies, drops) give their
# usual results under it.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/gc-stress"
mkdir -p "$output_directory"

build() { # source name
    "$compiler" build "$1" -o "$output_directory/$2" --no-cache \
        >"$output_directory/$2.log" 2>&1 || { cat "$output_directory/$2.log" >&2; exit 1; }
}

# expect <name> <status> <output, or * for any> [environment...]
expect() {
    local name=$1 expected_status=$2 expected_output=$3 output status
    shift 3
    set +e
    output=$(env "$@" ABLA_MAX_SECONDS=60 ABLA_MAX_MEMORY_MB=256 \
        "$project_root/tools/run-limited.sh" "$output_directory/$name" 2>&1)
    status=$?
    set -e
    if [[ $status -ne $expected_status ||
        ($expected_output != "*" && $output != "$expected_output") ]]; then
        echo "gc stress: $name ($*): status $status, output '$output'" >&2
        exit 1
    fi
}

# The knob: the same program, collected only under pressure by default.
build "$project_root/tests/cases/gc-stress/collects.ab" collects
expect collects 1 ""
expect collects 42 "" ABLA_GC_STRESS=1

# Earlier globals stay rooted while a later initializer collects, both with
# explicit collection alone and with a collection at every safe point.
build "$project_root/tests/cases/gc-stress/global-initializer.ab" global-initializer
expect global-initializer 42 ""
expect global-initializer 42 "" ABLA_GC_STRESS=1

# Each immutable field is read once before its loop. All three map operations
# and both appends run in the caller with a poll on each back edge. A mutable
# field in the last loop must be read again after reset.
forward="$project_root/tests/cases/gc-stress/forward-field.ab"
build "$forward" forward-field
expect forward-field 42 "" ABLA_GC_STRESS=1
"$compiler" --emit-llvm "$forward" > "$output_directory/forward-field.ll"
awk '
    /^define / { fields = reads = inserts = removes = appends = polls = 0 }
    /call .*@abla_field_get_reference\(/ { fields++ }
    /call .*@abla_array_append\(/ { appends++ }
    /call .*@abla_map_has\(/ { reads++ }
    /call .*@abla_map_set\(/ { inserts++ }
    /call .*@abla_map_remove\(/ { removes++ }
    /call .*@abla_runtime_memory_pressure_loop\(/ { polls++ }
    /^}/ && fields == 2 && reads == 1 && inserts == 1 && removes == 1 && appends == 2 && polls >= 2 { found = 1 }
    END { exit !found }
' "$output_directory/forward-field.ll" || { echo "gc stress: expected hoisted map and array fields and polled mutation loops" >&2; exit 1; }

modules="$project_root/tests/cases/modules"
for name in generator-nested generator-lazy generator-affine task-array-move \
    generator-task-capture string-retention bytes; do
    build "$modules/$name.ab" "$name"
done
# Fewer rounds of the loop-roots program: each of its calls collects here.
sed 's/round < 2000/round < 40/' "$modules/runtime-memory-loop-roots.ab" \
    > "$output_directory/loop-roots.ab"
build "$output_directory/loop-roots.ab" loop-roots
build "$project_root/tests/cases/gc-stress/callbacks.ab" callbacks
build "$project_root/tests/cases/gc-stress/process-arguments.ab" process-arguments
build "$project_root/tests/cases/gc-stress/string-slices.ab" string-slices
build "$project_root/tests/cases/gc-stress/large-ranges.ab" large-ranges
build "$project_root/tests/cases/gc-stress/array-growth.ab" array-growth

stress=ABLA_GC_STRESS=1
expect callbacks 42 "" $stress
expect array-growth 42 ""
expect array-growth 42 "" $stress
expect string-slices 42 "" $stress
expect large-ranges 42 "" $stress
expect process-arguments 42 "" $stress
expect generator-nested 0 114 $stress
expect generator-lazy 0 $'produce 0\ngot 0\nproduce 1\ngot 1\nproduce 2\ngot 2\ntotal 5050\nstart\nv 1\nclosed\n--\nstart\nv 1\nafter 1\nv 2\nafter 2\nclosed\n--\ndropping\na\nbb\nb!\nb!\nc\nu0\nu1\nu2\nc1\nc2\nzero\none\none!\nmany\no 10\nclose a\nclose r\nfirst 1\nlevel 0\nlevel 2\nlevel 4\nlevel 5\nend' $stress
expect generator-affine 0 $'got 7\ngot 8\ndrop 8\ndrop 7\n--\ngot 7\ngot 8\ngot 3\ndrop 8\ndrop 7\n--\ngot 1\ndefer sees 9\ndrop 9\ngot 2\n--\ngot 0\ngot 5\ndrop 5\n--\nend\ndrop 7' $stress
expect task-array-move 0 6 $stress
expect generator-task-capture 0 $'1\n4\nfinished 4' $stress
expect string-retention 42 "*" $stress
expect bytes 42 "" $stress
expect loop-roots 42 "" $stress
echo "gc stress: every safe point collects; generators, tasks, retained strings and loop roots hold"

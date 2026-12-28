#!/usr/bin/env bash
# Checked exports from C: results, contained panics (runtime ones and `panic`),
# message prefixes and full lengths, invalid result pointers, calls after a panic.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
output_directory=$project_root/build/checked-export
cases=$project_root/tests/cases/checked-export
mkdir -p "$output_directory"

library=$output_directory/libchecked.so
if [[ $(uname -s) == Darwin ]]; then library=$output_directory/libchecked.dylib; fi
"$compiler" build "$cases/library.ab" --emit shared-library -o "$library"
clang "$cases/caller.c" -L"$output_directory" -lchecked \
    -Wl,-rpath,"$output_directory" -o "$output_directory/caller"

set +e
ABLA_MAX_MEMORY_MB=256 ABLA_MAX_SECONDS=30 \
    "$project_root/tools/run-limited.sh" "$output_directory/caller"
status=$?
set -e
[[ $status -eq 42 ]] || exit 1

# The same foreign ABI must work on ELF and both Mach-O architectures.
abi_library=$output_directory/libabla_app.so
if [[ $(uname -s) == Darwin ]]; then abi_library=$output_directory/libabla_app.dylib; fi
"$compiler" build "$project_root/tests/cases/program-build/exported-library.ab" \
    --emit shared-library -o "$abi_library"
clang "$project_root/tests/cases/program-build/export-caller.c" \
    -L"$output_directory" -labla_app -Wl,-rpath,"$output_directory" \
    -o "$output_directory/foreign-caller"
"$output_directory/foreign-caller"
echo "foreign export: owned bytes survive GC, concatenation, callbacks, and checked results"

# A string parameter is the export's own copy: the library keeps it while the caller reuses its buffer.
for mode in "" --fast; do
    kept_library=$output_directory/libretained$mode.so
    if [[ $(uname -s) == Darwin ]]; then kept_library=$output_directory/libretained$mode.dylib; fi
    "$compiler" build "$cases/retained.ab" $mode --emit shared-library -o "$kept_library"
    clang "$cases/retained-caller.c" "$kept_library" -Wl,-rpath,"$output_directory" \
        -o "$output_directory/retained-caller$mode"
    "$output_directory/retained-caller$mode" || { echo "foreign export: a kept string parameter changed (${mode:-release})" >&2; exit 1; }
done
echo "foreign export: kept string parameters survive the caller's buffer"

# A `by lazy` body that panics while the reader's region is left, contained by a checked export.
lazy_library=$output_directory/liblazychecked.so
if [[ $(uname -s) == Darwin ]]; then lazy_library=$output_directory/liblazychecked.dylib; fi
"$compiler" build "$cases/lazy-library.ab" --emit shared-library -o "$lazy_library"
clang "$cases/lazy-caller.c" -L"$output_directory" -llazychecked \
    -Wl,-rpath,"$output_directory" -lpthread -o "$output_directory/lazy-caller"
ABLA_MAX_MEMORY_MB=256 ABLA_MAX_SECONDS=30 \
    "$project_root/tools/run-limited.sh" "$output_directory/lazy-caller"
echo "lazy checked export: a contained panic in a body run with the region left"

# `by lazy` values read first by threads the library did not start: a body runs once between them, and a body whose panic was
# contained leaves its value failed for the readers that waited for it and for those after them (tests/cases/lazy/host-threads).
host_cases=$project_root/tests/cases/lazy/host-threads
host_library=$output_directory/liblazyhost.so
if [[ $(uname -s) == Darwin ]]; then host_library=$output_directory/liblazyhost.dylib; fi
"$compiler" build "$host_cases/library.ab" --emit shared-library -o "$host_library"
clang "$host_cases/caller.c" -L"$output_directory" -llazyhost \
    -Wl,-rpath,"$output_directory" -lpthread -o "$output_directory/lazy-host"
for stress in 0 1; do
    set +e
    ABLA_GC_STRESS=$stress ABLA_MAX_MEMORY_MB=1024 ABLA_MAX_SECONDS=90 \
        "$project_root/tools/run-limited.sh" "$output_directory/lazy-host"
    status=$?
    set -e
    [[ $status -eq 42 ]] || { echo "lazy host threads (ABLA_GC_STRESS=$stress): exited with $status" >&2; exit 1; }
done
echo "lazy host threads: a body runs once between first readers on host threads, and a contained panic leaves the value failed"

# Run the two halves of the Linux guide together, including the loader path.
if [[ $(uname -s)-$(uname -m) == Linux-x86_64 ]]; then
    guide=$output_directory/guide
    mkdir -p "$guide"
    for pair in abla:sample.ab c:host.c; do
        awk -v language="${pair%:*}" '
            /^### Call an Abla shared library from C$/ { section = 1; next }
            section && /^#/ && !printing { exit }
            section && $1 == "```" language { printing = 1; next }
            printing && /^```/ { exit }
            printing { print }
        ' "$project_root/docs/packages.md" > "$guide/${pair#*:}"
    done
    "$compiler" build "$guide/sample.ab" --emit shared-library -o "$guide/libsample.so"
    clang "$guide/host.c" -L"$guide" -lsample -Wl,-rpath,'$ORIGIN' -o "$guide/host"
    "$guide/host" > "$guide/output"
    printf 'Hi Zoë\nnegative\n' | cmp - "$guide/output"
fi

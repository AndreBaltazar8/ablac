#!/usr/bin/env bash
# The checked typed accessors of NativeByteBuffer (16/32-bit, signed, f32/f64 loads and stores at any byte offset) and the
# NativeView over foreign memory read and write inside their bounds and are refused outside them: tests/cases/native-view,
# run (exit 42, "native-view 0") under both compile-time tiers; making a view from an address in an ordinary function is
# native.trust:nativeView.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
[[ $compiler == /* ]] || compiler="$project_root/$compiler"
case_directory="$project_root/tests/cases/native-view"
output_directory="$project_root/build/native-view"
rm -rf "$output_directory"
mkdir -p "$output_directory"

export ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-4096}
for mode in interp jit; do
    program="$output_directory/main-$mode"
    (cd "$case_directory" && ABLA_COMPILE_EVAL=$mode "$compiler" build main.ab -o "$program" --no-cache)
    set +e
    output=$("$program")
    status=$?
    set -e
    [[ $status == 42 && $output == "native-view 0" ]] ||
        { echo "native-view ($mode): exited $status, printed: $output" >&2; exit 1; }
done

set +e
log=$("$compiler" build "$case_directory/untrusted.ab" -o "$output_directory/untrusted" --no-cache 2>&1)
status=$?
set -e
[[ $status != 0 && $log == *"native.trust:nativeView"* ]] ||
    { echo "native-view: an ordinary function made a view: $log" >&2; exit 1; }

echo "native-view: typed loads and stores are checked; a view is made only by trusted code"

#!/usr/bin/env bash
set -euo pipefail

project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
compiler=${1:-$project_root/build/ablac}
output_root=$project_root/build/floating-point-test

mkdir -p "$output_root"
"$compiler" build \
    "$project_root/tests/cases/modules/floating-point.ab" \
    -o "$output_root/floating-point"
set +e
"$output_root/floating-point"
floating_status=$?
set -e
test "$floating_status" -eq 42

"$compiler" build \
    "$project_root/tests/cases/modules/floating-math.ab" \
    -o "$output_root/floating-math"
set +e
"$output_root/floating-math"
math_status=$?
set -e
test "$math_status" -eq 42

"$compiler" build \
    "$project_root/tests/cases/modules/floating-text.ab" \
    -o "$output_root/floating-text"
set +e
"$output_root/floating-text"
text_status=$?
set -e
test "$text_status" -eq 42

"$compiler" build \
    "$project_root/tests/cases/modules/floating-f32-storage.ab" \
    -o "$output_root/floating-f32-storage"
set +e
"$output_root/floating-f32-storage"
f32_status=$?
set -e
test "$f32_status" -eq 42

"$compiler" build \
    "$project_root/tests/cases/modules/floating-f32-rounding.ab" \
    -o "$output_root/floating-f32-rounding"
set +e
"$output_root/floating-f32-rounding"
f32_rounding_status=$?
set -e
test "$f32_rounding_status" -eq 42

"$compiler" build --project \
    "$project_root/tests/cases/floating-native" \
    -o "$output_root/floating-native"
set +e
"$output_root/floating-native"
native_status=$?
set -e
test "$native_status" -eq 42
# On Linux the libm dependency is a shared library of its own; macOS keeps
# libm inside libSystem.
if [[ $(uname -s) == Linux ]]; then
    rg -q 'Shared library: \[libm' <<<"$(llvm-readelf -d "$output_root/floating-native")"
fi

if "$compiler" build \
    "$project_root/tests/cases/modules/invalid-floating-mixed.ab" \
    -o "$output_root/invalid-mixed" \
    >"$output_root/invalid-mixed.stdout" \
    2>"$output_root/invalid-mixed.stderr"; then
    echo 'mixed integer/floating arithmetic unexpectedly compiled' >&2
    exit 1
fi
rg -q 'arithmetic.type' "$output_root/invalid-mixed.stderr"

# Floats evaluate at compile time (see test-compile-time-floats).
"$compiler" build \
    "$project_root/tests/cases/modules/floating-compile-time.ab" \
    -o "$output_root/compile-time"
set +e
"$output_root/compile-time"
compile_time_status=$?
set -e
[[ $compile_time_status -eq 42 ]] || exit 1

# pow's special cases, as its comment in abla/math promises.
"$compiler" build \
    "$project_root/tests/cases/modules/floating-pow-special.ab" \
    -o "$output_root/floating-pow-special"
set +e
"$output_root/floating-pow-special"
pow_status=$?
set -e
[[ $pow_status -eq 42 ]] || exit 1

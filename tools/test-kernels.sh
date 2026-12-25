#!/usr/bin/env bash
# `@kernel` functions (#1233, docs/language.md#gpu-kernels):
#   - abla-grad's NVFP4 matvec as a kernel on the CPU backend agrees with an independent f64 reference (nvfp4-cpu.ab);
#   - the half-precision conversions (bf16, f16, FP8 E4M3, f16x2 and bf16x2 fma, rounded ints) give CUDA C's bits on the CPU
#     (half-cpu.ab), and the two fmas are the GPU's fma.rn.f16x2 and fma.rn.bf16x2 in the PTX (half-fma-ptx.ab);
#   - SIMD-group tiles on the CPU: f16, bf16 and f32 64 x 64 x 64 GEMMs match an FP64 product (tile-cpu.ab); a tile's
#     elements and storage are opaque on every backend (refused-tile-forge-*.ab), and a literal tile stride below 8 is
#     refused (refused-tile-stride-*.ab);
#   - decimal f64 literals in a kernel keep their f64 bits in the PTX, on any host (literal-ptx.ab);
#   - `f64(n)`, `int(x)` and the other number conversions in a kernel are the PTX's cvt, saturating for a float to an integer (convert-ptx.ab);
#   - an extension method and a free function spelled alike (int.twice, int_twice) keep their own bodies in one kernel
#     (same-spelled-helpers.ab);
#   - a kernel outside the subset is refused when the program is built, naming the rule: a string (kernel.operation), a
#     recursive call (kernel.recursion), a result (kernel.signature), native code (kernel.call);
#   - kernelMsl() (the Metal emitter): golden .metal outputs (the argument struct's layout, scalar semantics,
#     structured control flow, bounds-checked buffers, ids and SIMD-group operations, threadgroup memory, atomics,
#     vector and narrow accesses, half precision, dp4a and byte permutes, KernelArray and @unroll, const parameters,
#     math, wrapping arithmetic, SIMD-group tiles), kernel.metal-unsupported:<feature> refusals (an f64 parameter of a
#     kernel entry among them, at its source line), and a host run of the emitted wrapping hash;
#   - the Linux MSL helpers (tools/msl, part of the checkout: missing headers fail the run; the checks are skipped
#     without a clang++, the runner on a host other than Linux): the stub metal_stdlib type-checks the MSL of every MSL
#     program and rejects seeded bad MSL (an address-space mismatch, a double), and the CPU-thread runner runs msl-run.ab's
#     MSL (each mapping group's kernels, every structurizer case, SIMD-group operations after divergence and in
#     data-dependent loops, shuffles at literal, negative and run-time distances of 32 and past, the tile GEMMs) against
#     kernelRunCpu, models, an FP64 product and, for 32-lane SIMD groups, the GPU's results, and fails a threadgroup
#     barrier that a returned thread never reaches. Neither is Metal: the MSL is compiled for real only by Metal's
#     newLibraryWithSource on a Mac;
#   - on CUDA (tests/cases/kernel-cuda, the compiler's PTX through abla/kernel/cuda): vadd equals the CPU's result and the
#     NVFP4 matvec agrees with it and the tile GEMMs match an FP64 product, where the machine has the CUDA driver
#     (libcuda) and a GPU; skipped with a message otherwise. The GPU run takes abla-grad's GPU lock (/tmp/abla-grad-gpu.lock), which its model runs share.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=$root/build/kernels
rm -rf "$out"
mkdir -p "$out"
fail() { echo "kernels: $1" >&2; exit 1; }
cases=tests/cases/kernel
# The Linux MSL helpers are committed with the MSL tests: a missing header is a broken checkout, never a reason to skip.
for header in tools/msl/metal_stdlib tools/msl/metal_vectors.h tools/msl/cpu/metal_stdlib; do
    [[ -f $header ]] || fail "$header is missing: the checkout is incomplete (tools/msl is part of it)"
done

"$compiler" --diagnostic-format=legacy build "$cases/nvfp4-cpu.ab" -o "$out/nvfp4-cpu" --fast --no-cache > "$out/nvfp4-cpu.log" 2>&1 ||
    fail "nvfp4-cpu did not build: $(head -4 "$out/nvfp4-cpu.log")"
"$out/nvfp4-cpu" > "$out/nvfp4-cpu.out" 2>&1 || fail "nvfp4-cpu: $(cat "$out/nvfp4-cpu.out")"

# Tensor cores on the CPU backend (#1304): kernelMmaF16 stops the program and says it needs a GPU subgroup.
"$compiler" --diagnostic-format=legacy build "$cases/mma-cpu.ab" -o "$out/mma-cpu" --fast --no-cache > "$out/mma-cpu.log" 2>&1 ||
    fail "mma-cpu did not build: $(head -4 "$out/mma-cpu.log")"
if "$out/mma-cpu" > "$out/mma-cpu.out" 2>&1 || ! grep -q "kernelMmaF16 needs a GPU subgroup of 32 lanes" "$out/mma-cpu.out"; then
    fail "mma-cpu: $(cat "$out/mma-cpu.out")"
fi

# Dynamic shared memory kept past its launch (#1139 K1): writes through the kept buffers change no live array.
"$compiler" --diagnostic-format=legacy build "$cases/shared-kept.ab" -o "$out/shared-kept" --fast --no-cache > "$out/shared-kept.log" 2>&1 ||
    fail "shared-kept did not build: $(head -4 "$out/shared-kept.log")"
"$out/shared-kept" > "$out/shared-kept.out" 2>&1 && grep -qx "words changed in live arrays: 0" "$out/shared-kept.out" &&
    grep -qx "read back: 1094795585" "$out/shared-kept.out" || fail "shared-kept: $(cat "$out/shared-kept.out")"

# The half-precision conversions (#1302) on the CPU backend give CUDA C's bits on the 4090 for every input of the set
# (tools/probe-kernel-half.cu printed the hashes half-cpu.ab records).
"$compiler" --diagnostic-format=legacy build "$cases/half-cpu.ab" -o "$out/half-cpu" --fast --no-cache > "$out/half-cpu.log" 2>&1 ||
    fail "half-cpu did not build: $(head -4 "$out/half-cpu.log")"
"$out/half-cpu" > "$out/half-cpu.out" 2>&1 || fail "half-cpu: $(cat "$out/half-cpu.out")"

# The packed fmas are the GPU's own instructions in the PTX (half-fma-ptx.ab), on any host.
"$compiler" --diagnostic-format=legacy build "$cases/half-fma-ptx.ab" -o "$out/half-fma-ptx" --fast --no-cache > "$out/half-fma-ptx.log" 2>&1 ||
    fail "half-fma-ptx did not build: $(head -4 "$out/half-fma-ptx.log")"
"$out/half-fma-ptx" > "$out/half-fma.ptx" 2> "$out/half-fma-ptx.err" || fail "half-fma-ptx: $(cat "$out/half-fma-ptx.err")"
grep -Eq '^\.target sm_80([[:space:],]|$)' "$out/half-fma.ptx" || fail "half-fma-ptx: expected sm_80"
grep -q "fma.rn.f16x2" "$out/half-fma.ptx" && grep -q "fma.rn.bf16x2" "$out/half-fma.ptx" ||
    fail "half-fma-ptx: no fma.rn.f16x2 or fma.rn.bf16x2 in the PTX: $(grep -E "fma|cvt" "$out/half-fma.ptx" | head -3)"

# The conversion kernels use FP8, requiring sm_89. Widening bf16 preserves the
# input bits in the high half of the f32 word, including NaN payloads.
"$compiler" --diagnostic-format=legacy build "$cases/half-conversions-ptx.ab" -o "$out/half-conversions" --fast --no-cache > "$out/half-conversions.log" 2>&1 ||
    fail "half-conversions did not build: $(head -4 "$out/half-conversions.log")"
"$out/half-conversions" > "$out/half-conversions.ptx"
grep -Eq '^\.target sm_89([[:space:],]|$)' "$out/half-conversions.ptx" || fail "half-conversions: expected sm_89"
for op in cvt.rn.f16.f32 cvt.rn.bf16.f32 cvt.f32.f16 cvt.rn.satfinite.e4m3x2.f32 cvt.rn.f16x2.e4m3x2; do
    awk -v op="$op" '$1 == op { found = 1 } END { exit !found }' "$out/half-conversions.ptx" ||
        fail "half-conversions: missing $op"
done
grep -Eq 'shl\.b32[[:space:]].*, 16;' "$out/half-conversions.ptx" || fail "half-conversions: missing bf16 widening shift"

# The f32x4 stores are one 16-byte store in the PTX (store4-ptx.ab), on any host: store4 has it beside its checked
# per-lane stores, and store4Aligned is that store alone. The GPU's floats4 case compares values, which four scalar
# stores also get right.
"$compiler" --diagnostic-format=legacy build "$cases/store4-ptx.ab" -o "$out/store4-ptx" --fast --no-cache > "$out/store4-ptx.log" 2>&1 ||
    fail "store4-ptx did not build: $(head -4 "$out/store4-ptx.log")"
"$out/store4-ptx" > "$out/store4.ptx" 2> "$out/store4-ptx.err" || fail "store4-ptx: $(cat "$out/store4-ptx.err")"
# Each kernel's own lines: from its .entry to the next one.
awk '/\.entry store4Ptx/{on=1} /\.entry store4AlignedPtx/{on=0} on' "$out/store4.ptx" > "$out/store4-checked.ptx"
awk '/\.entry store4AlignedPtx/{on=1} /\.entry store4Ptx/{on=0} on' "$out/store4.ptx" > "$out/store4-aligned.ptx"
grep -E 'st(\.global)?\.v4\.(f32|b32)' "$out/store4-checked.ptx" > /dev/null ||
    fail "store4-ptx: store4 has no 16-byte store: $(grep -E 'st(\.global)?\.' "$out/store4-checked.ptx" | head -3)"
grep -E 'st(\.global)?\.v4\.(f32|b32)' "$out/store4-aligned.ptx" > /dev/null ||
    fail "store4-ptx: store4Aligned has no 16-byte store: $(grep -E 'st(\.global)?\.' "$out/store4-aligned.ptx" | head -3)"
if grep -E 'st(\.global)?\.(f32|b32)' "$out/store4-aligned.ptx" > /dev/null; then
    fail "store4-ptx: store4Aligned stores lane by lane: $(grep -E 'st(\.global)?\.(f32|b32)' "$out/store4-aligned.ptx" | head -3)"
fi

# The checked word load has a vector path and a scalar fallback. The checked
# byte load handles arbitrary alignment. The trusted variants each promise
# one vector load, so their two inputs must give two loads of the same width.
"$compiler" --diagnostic-format=legacy build "$cases/words-ptx.ab" -o "$out/words-ptx" --fast --no-cache > "$out/words-ptx.log" 2>&1 ||
    fail "words-ptx did not build: $(head -4 "$out/words-ptx.log")"
"$out/words-ptx" > "$out/words.ptx"
for kernel in pairs2 words4; do
    if [[ $kernel == pairs2 ]]; then lanes=2; else lanes=4; fi
    for entry in "$kernel" "$kernel"Aligned; do
        awk -v name="$entry" '/\.entry / {on = index($0, ".entry " name "(") != 0} on' "$out/words.ptx" > "$out/$entry.ptx"
        loads=$(grep -Ec "ld\.global\.v$lanes\.(b|u)32[[:space:]]" "$out/$entry.ptx" || true)
        if [[ $entry == *Aligned ]]; then
            [[ $loads == 2 ]] || fail "$entry: expected two v$lanes loads, got $loads"
        else
            (( loads >= 1 )) || fail "$entry: missing checked v$lanes load"
        fi
    done
done
grep -q 'ld\.global\.s8[[:space:]]' "$out/words4.ptx" || fail "words4: missing signed byte load"

# SIMD-group tiles (#1233) on the CPU backend, a subgroup of one thread holding each whole tile: tilegemm.ab's GEMMs
# match an FP64 product, and tiles partly outside a buffer, or with rows less than 8 elements apart, load zeros and store
# nothing.
"$compiler" --diagnostic-format=legacy build "$cases/tile-cpu.ab" -o "$out/tile-cpu" --fast --no-cache > "$out/tile-cpu.log" 2>&1 ||
    fail "tile-cpu did not build: $(head -4 "$out/tile-cpu.log")"
"$out/tile-cpu" > "$out/tile-cpu.out" 2>&1 && grep -q "^tile-cpu: .*: true$" "$out/tile-cpu.out" ||
    fail "tile-cpu: $(cat "$out/tile-cpu.out")"
# A tile is opaque: reading its elements, or making one from an array or from CPU storage of one's own, is refused by the
# tiles' own types when the program is built, in host code on the CPU backend and in a @kernel for CUDA and for Metal.
for backend in cpu ptx msl; do
    name=refused-tile-forge-$backend
    status=0
    "$compiler" --diagnostic-format=legacy build "$cases/$name.ab" -o "$out/$name" --fast --no-cache > "$out/$name.log" 2>&1 || status=$?
    [[ $status != 0 ]] || fail "$name built"
    for expected in 'member:KernelTileF32\.values' 'constructor\.argument:KernelTileF16' \
        'name\.private:[^ ]*KernelCpuTileF32\.values' 'name\.private:KernelCpuTileBf16'; do
        grep -q "error\[E_SEMANTIC\]: $expected" "$out/$name.log" ||
            fail "$name: no $expected error: $(head -3 "$out/$name.log")"
    done
done
# A tile's rows are at least 8 elements apart: each of the four tile accesses with a literal stride below 8, a negative
# one too, and the negated literals -9223372036854775808 (the minimum int, which negates to itself) and
# -0xfffffffffffffffc (4) are kernel.tile-stride for the CPU backend, CUDA and Metal, and a stride of 8 is not
# (tileEdges checks that a computed one loads zeros and stores nothing).
for backend in cpu ptx msl; do
    name=refused-tile-stride-$backend
    status=0
    "$compiler" --diagnostic-format=legacy build "$cases/$name.ab" -o "$out/$name" --fast --no-cache > "$out/$name.log" 2>&1 || status=$?
    [[ $status != 0 ]] || fail "$name built"
    [[ $(grep -c "error\[E_SEMANTIC\]: kernel\.tile-stride:stride:" "$out/$name.log") == 6 ]] ||
        fail "$name: not six kernel.tile-stride refusals: $(grep error "$out/$name.log" | head -8)"
    for kernel in narrowMinimum narrowWrapped; do
        grep -q "error\[E_SEMANTIC\]: kernel\.tile-stride:stride:.*$kernel" "$out/$name.log" ||
            fail "$name: $kernel's stride is not refused: $(grep error "$out/$name.log" | head -8)"
    done
    ! grep -q "wideEnough" "$out/$name.log" || fail "$name: a stride of 8 is refused: $(grep wideEnough "$out/$name.log")"
done

# Decimal f64 literals keep their value in the PTX (literal-ptx.ab), on any host: the lowering once read every one as 0.
"$compiler" --diagnostic-format=legacy build "$cases/literal-ptx.ab" -o "$out/literal-ptx" --fast --no-cache > "$out/literal-ptx.log" 2>&1 ||
    fail "literal-ptx did not build: $(head -4 "$out/literal-ptx.log")"
"$out/literal-ptx" > "$out/literal.ptx" 2> "$out/literal-ptx.err" || fail "literal-ptx: $(cat "$out/literal-ptx.err")"
grep -q 0d40A0000000000000 "$out/literal.ptx" && grep -q 0d3FB999999999999A "$out/literal.ptx" ||
    fail "literal-ptx: 2048.0 or 0.1 lost its value in the PTX: $(grep -E "0d[0-9A-F]{16}" "$out/literal.ptx" | head -3)"

# Number conversions in a kernel (convert-ptx.ab), on any host: an integer to a float, a float to an integer (saturating, NaN 0) and f64 to f32.
"$compiler" --diagnostic-format=legacy build "$cases/convert-ptx.ab" -o "$out/convert-ptx" --fast --no-cache > "$out/convert-ptx.log" 2>&1 ||
    fail "convert-ptx did not build: $(head -4 "$out/convert-ptx.log")"
"$out/convert-ptx" > "$out/convert.ptx" 2> "$out/convert-ptx.err" || fail "convert-ptx: $(cat "$out/convert-ptx.err")"
for instruction in cvt.rn.f64.u64 cvt.rn.f32.f64 cvt.rn.f32.s64 cvt.rzi.s64.f32 setp.nan.f32; do
    grep -q "$instruction" "$out/convert.ptx" || fail "convert-ptx: no $instruction in the PTX"
done

# Helpers spelled alike apart from . and _ stay apart (#1317): the CPU's values, and one entry in the PTX.
"$compiler" --diagnostic-format=legacy build "$cases/same-spelled-helpers.ab" -o "$out/same-spelled-helpers" --fast --no-cache > "$out/same-spelled-helpers.log" 2>&1 ||
    fail "same-spelled-helpers did not build: $(head -4 "$out/same-spelled-helpers.log")"
"$out/same-spelled-helpers" > "$out/same-spelled.ptx" 2> "$out/same-spelled-helpers.err" ||
    fail "same-spelled-helpers: $(cat "$out/same-spelled-helpers.err")"
[[ $(grep -c "\.entry sameSpelled(" "$out/same-spelled.ptx") == 1 ]] ||
    fail "same-spelled-helpers: not exactly one sameSpelled entry in the PTX"

# Metal (the MSL emitter, #1233): kernelMsl()'s text matches each golden .metal byte for byte (the argument struct's
# layout, scalar semantics, structured control flow, bounds-checked buffers, ids and SIMD-group operations, threadgroup
# memory and barriers, atomics, vector and narrow accesses, half precision on packed bits, dp4a and byte permutes,
# KernelArray with @unroll, const parameters, the math builtins, wrapping arithmetic, SIMD-group tiles as simdgroup_matrix
# loads, products and stores, the hazards of Metal's scopes, C++'s evaluation and its types, and the f32x4 stores), its
# manifest lines match kernelPtx()'s for the same program, and what the Metal lowering does not have is refused with
# kernel.metal-unsupported:<feature> at its source line.
for case in msl-abi msl-scalar msl-flow msl-buffers msl-subgroup msl-shared msl-atomics msl-vector msl-narrow \
    msl-half msl-bits msl-array msl-const msl-math msl-wrap msl-tile msl-hazards msl-store4; do
    "$compiler" --diagnostic-format=legacy build "$cases/$case.ab" -o "$out/$case" --fast --no-cache > "$out/$case.log" 2>&1 ||
        fail "$case did not build: $(head -4 "$out/$case.log")"
    "$out/$case" > "$out/$case.metal" 2>&1 || fail "$case: $(cat "$out/$case.metal")"
    diff "$cases/$case.metal" "$out/$case.metal" > "$out/$case.diff" 2>&1 ||
        fail "$case: kernelMsl() differs from the golden .metal: $(head -20 "$out/$case.diff")"
    ! grep -q goto "$out/$case.metal" || fail "$case: the Metal lowering emitted a goto"
done
# The f32x4 stores are one 16-byte store in the MSL too (msl-store4.ab), as in the PTX (store4-ptx.ab): store4's helper
# has it as a packed_float4 store (no alignment to test: a pointer in Metal's device or threadgroup space is not cast to
# an integer), taken when the four elements are inside, beside its checked stores a lane, for device and threadgroup
# memory; store4Aligned is the aligned float4 store alone. msl-run compares their values at offsets 0, 1 and 3, which
# four scalar stores also get right.
store4=$out/msl-store4.metal
for space in device threadgroup; do
    awk "/^static inline void abla_store4_f32_$space\\(/{on=1} on{print} on && /^}\$/{on=0}" "$store4" > "$out/store4-msl-$space.metal"
    grep -qF "*($space packed_float4*)(p + u) = packed_float4(v);" "$out/store4-msl-$space.metal" ||
        fail "msl-store4: store4 in $space memory has no packed_float4 store: $(head -6 "$out/store4-msl-$space.metal")"
    ! grep -qE 'unsigned long\)\(p|uintptr|& 15UL' "$out/store4-msl-$space.metal" ||
        fail "msl-store4: store4 in $space memory casts a pointer to an integer: $(head -6 "$out/store4-msl-$space.metal")"
done
for kernel in stores4:checked stores4Shared:shared stores4Aligned:aligned; do
    IFS=: read -r name file <<< "$kernel"
    awk "/^kernel void $name\\(/{on=1} on{print} on && /^}\$/{on=0}" "$store4" > "$out/store4-msl-$file.metal"
done
grep -qF "abla_store4_f32_device(args.out," "$out/store4-msl-checked.metal" &&
    grep -qF "abla_store4_f32_threadgroup(" "$out/store4-msl-shared.metal" ||
    fail "msl-store4: a store4 does not go through its address space's helper"
grep -qF "*(device float4*)(args.out + " "$out/store4-msl-aligned.metal" ||
    fail "msl-store4: store4Aligned has no 16-byte float4 store: $(grep -F args.out "$out/store4-msl-aligned.metal" | head -3)"
if grep -qE 'args\.out\[|abla_store4_f32_' "$out/store4-msl-aligned.metal"; then
    fail "msl-store4: store4Aligned stores lane by lane: $(grep -E 'args\.out\[|abla_store4_f32_' "$out/store4-msl-aligned.metal" | head -3)"
fi
# The emitted abla_k_hashOf wraps its i64 arithmetic as the CPU does: run it on the host (the emitted MSL is C++ with a
# stub metal_stdlib; hashOf touches no Metal builtins) and compare with the program's own CPU result, printed first.
if command -v clang++ > /dev/null 2>&1; then
    mkdir -p "$out/wrap-stub"
    printf '#pragma once\n#define kernel\n#define device\n#define constant\n#define threadgroup\nnamespace metal { typedef unsigned int uint; }\n' \
        > "$out/wrap-stub/metal_stdlib"
    cp "$out/msl-wrap.metal" "$out/wrap-host.cpp"
    printf '#include <stdio.h>\nint main() { printf("%%ld\\n", abla_k_hashOf(5, 8)); return 0; }\n' >> "$out/wrap-host.cpp"
    clang++ -std=c++20 -DABLA_MSL_CHECK -I "$out/wrap-stub" "$out/wrap-host.cpp" -o "$out/wrap-host" \
        > "$out/wrap-host.log" 2>&1 || fail "msl-wrap: the host build of the emitted MSL failed: $(head -6 "$out/wrap-host.log")"
    expected=$(sed -n 's|^// hashOf(5, 8) = ||p' "$out/msl-wrap.metal")
    actual=$("$out/wrap-host")
    [[ $actual == "$expected" ]] ||
        fail "msl-wrap: the emitted abla_k_hashOf(5, 8) gives $actual on the host, the CPU gives $expected"
fi
"$compiler" --diagnostic-format=legacy build "$cases/msl-abi-ptx.ab" -o "$out/msl-abi-ptx" --fast --no-cache > "$out/msl-abi-ptx.log" 2>&1 ||
    fail "msl-abi-ptx did not build: $(head -4 "$out/msl-abi-ptx.log")"
"$out/msl-abi-ptx" > "$out/msl-abi.ptx" 2>&1 || fail "msl-abi-ptx: $(cat "$out/msl-abi.ptx")"
grep '^// abla-kernel' "$out/msl-abi.ptx" > "$out/msl-abi.ptx.lines"
grep '^// abla-kernel' "$out/msl-abi.metal" > "$out/msl-abi.metal.lines"
diff "$out/msl-abi.ptx.lines" "$out/msl-abi.metal.lines" > /dev/null ||
    fail "msl-abi: kernelMsl()'s manifest lines differ from kernelPtx()'s"
for refused in f64:f64 f64arg:f64 name:name mma:mma-sync bf16fma:bf16x2-fma; do
    IFS=: read -r name feature <<< "$refused"
    status=0
    "$compiler" --diagnostic-format=legacy build "$cases/refused-msl-$name.ab" -o "$out/refused-msl-$name" --fast --no-cache \
        > "$out/refused-msl-$name.log" 2>&1 || status=$?
    [[ $status != 0 ]] || fail "refused-msl-$name built"
    grep -q "error\[E_SEMANTIC\]: kernel\.metal-unsupported:$feature:" "$out/refused-msl-$name.log" ||
        fail "refused-msl-$name: no kernel.metal-unsupported:$feature: $(head -3 "$out/refused-msl-$name.log")"
    grep -q "source\[kernel\]:[^ ]*refused-msl-$name\.ab:" "$out/refused-msl-$name.log" ||
        fail "refused-msl-$name: no source line in the program's own code: $(head -4 "$out/refused-msl-$name.log")"
    # Without kernelMsl() the same kernels still build for CUDA (their kernelPtx() variants).
    if [[ -f $cases/refused-msl-$name-ptx.ab ]]; then
        "$compiler" --diagnostic-format=legacy build "$cases/refused-msl-$name-ptx.ab" -o "$out/refused-msl-$name-ptx" --fast --no-cache \
            > "$out/refused-msl-$name-ptx.log" 2>&1 ||
            fail "refused-msl-$name-ptx did not build: $(head -4 "$out/refused-msl-$name-ptx.log")"
    fi
done
# The MSL differential (msl-run.ab): the golden cases' kernels, diverge's SIMD-group operations under divergence, the tile
# GEMMs and a float remainder, their inputs and expected results printed as comments before the program's kernelMsl().
"$compiler" --diagnostic-format=legacy build "$cases/msl-run.ab" -o "$out/msl-run" --fast --no-cache > "$out/msl-run.log" 2>&1 ||
    fail "msl-run did not build: $(head -4 "$out/msl-run.log")"
"$out/msl-run" > "$out/msl-run.metal" 2> "$out/msl-run.err" || fail "msl-run: $(cat "$out/msl-run.err")"
# The Linux MSL helpers (tools/msl) need a clang++: the stub metal_stdlib type-checks the MSL of every MSL program here
# (device, constant and threadgroup as address spaces, no double), and rejects the seeded bad programs msl-bad-*.metal.
msl="the stub check and the CPU-thread runner skipped (no clang++ on this machine)"
stub=(clang++ -std=c++20 -fsyntax-only -x c++ -nostdinc++ -DABLA_MSL_CHECK -Wno-unknown-attributes
    -Wno-unused-command-line-argument -I "$root/tools/msl")
if command -v clang++ > /dev/null 2>&1; then
    checked=0
    for metal in "$out"/msl-*.metal; do
        name=$(basename "$metal" .metal)
        "${stub[@]}" "$metal" > "$out/$name.stub.log" 2>&1 ||
            fail "$name: the stub metal_stdlib rejects the emitted MSL: $(grep -A2 error "$out/$name.stub.log" | head -12)"
        checked=$((checked + 1))
    done
    [[ $checked -ge 19 ]] || fail "the stub check found $checked MSL programs, not the 18 goldens and msl-run"
    for bad in space:"pass pointer to address space .1. as a pointer to address space .3." double:MSL_HAS_NO_DOUBLE; do
        IFS=: read -r name expected <<< "$bad"
        status=0
        "${stub[@]}" "$cases/msl-bad-$name.metal" > "$out/msl-bad-$name.log" 2>&1 || status=$?
        [[ $status != 0 ]] || fail "msl-bad-$name: the stub metal_stdlib accepts it"
        grep -q "$expected" "$out/msl-bad-$name.log" ||
            fail "msl-bad-$name: no error naming $expected: $(grep error "$out/msl-bad-$name.log" | head -3)"
    done
    echo "kernels: the stub metal_stdlib type-checks the MSL of $checked programs and rejects 2 seeded bad ones (an address-space mismatch, a double)"
    msl="the stub check holds ($checked programs)"
fi

for refused in string:operation:string recursion:recursion:depth result:signature native:call:ablaLinuxSyscall launch-target:launch-bounds:helper launch-range:launch-bounds:wide array-index:array-index:index array-size:array-size:count buffers-index:buffers-index:2 name:name:abla_k_answer; do
    IFS=: read -r name rule detail <<< "$refused"
    status=0
    "$compiler" --diagnostic-format=legacy build "$cases/refused-$name.ab" -o "$out/refused-$name" --fast --no-cache > "$out/refused-$name.log" 2>&1 ||
        status=$?
    [[ $status != 0 ]] || fail "refused-$name built"
    grep -q "error\[E_SEMANTIC\]: kernel\.$rule:" "$out/refused-$name.log" ||
        fail "refused-$name: no kernel.$rule: $(head -3 "$out/refused-$name.log")"
    [[ $rule == signature ]] || grep -q "kernel\.$rule:[^ ]*$detail" "$out/refused-$name.log" ||
        fail "refused-$name: kernel.$rule does not name $detail: $(head -3 "$out/refused-$name.log")"
    # The refusal says where: the kernel's declaration (these had a name and no source line).
    grep -q "^  --> .*refused-$name.ab:[0-9]*:[0-9]*$" "$out/refused-$name.log" ||
        fail "refused-$name: no place: $(head -4 "$out/refused-$name.log")"
done

# The CUDA host types (#1139 area 13): a device and device memory made by hand are refused outside trusted code.
status=0
"$compiler" --diagnostic-format=legacy build "$cases/refused-cuda-forge.ab" -o "$out/refused-cuda-forge" --fast --no-cache > "$out/refused-cuda-forge.log" 2>&1 || status=$?
[[ $status != 0 ]] || fail "refused-cuda-forge built"
for name in CudaKernelDevice CudaKernelMemory; do
    grep -q "error\[E_SEMANTIC\]: native\.trust:.*$name" "$out/refused-cuda-forge.log" ||
        fail "refused-cuda-forge: no native.trust error naming $name: $(head -3 "$out/refused-cuda-forge.log")"
done

# Device memory is a device address (#1139 area 13): CudaKernelMemory's views have no host load or store and are no KernelF32Buffer for
# the CPU backend, and a buffer's or view's address is for trusted code only. All refused when the program is built (no GPU needed).
for refused in device-host-load:CudaKernelF32View device-cpu-run:CudaKernelF32View; do
    IFS=: read -r name type <<< "$refused"
    status=0
    "$compiler" --diagnostic-format=legacy build "$cases/refused-$name.ab" -o "$out/refused-$name" --fast --no-cache > "$out/refused-$name.log" 2>&1 || status=$?
    [[ $status != 0 ]] || fail "refused-$name built"
    grep "error\[E_SEMANTIC\]:.*$type" "$out/refused-$name.log" > /dev/null ||
        fail "refused-$name: no error naming $type: $(head -3 "$out/refused-$name.log")"
done
status=0
"$compiler" --diagnostic-format=legacy build "$cases/refused-buffer-address.ab" -o "$out/refused-buffer-address" --fast --no-cache > "$out/refused-buffer-address.log" 2>&1 ||
    status=$?
[[ $status != 0 ]] || fail "refused-buffer-address built"
for name in CudaKernelF32View KernelF32Buffer; do
    grep "error\[E_SEMANTIC\]: native\.trust:$name\.address" "$out/refused-buffer-address.log" > /dev/null ||
        fail "refused-buffer-address: no native.trust error for $name.address: $(head -3 "$out/refused-buffer-address.log")"
done
# A launch's argument list is the builder's: neither made by hand nor added to directly (a forged address and count).
status=0
"$compiler" --diagnostic-format=legacy build "$cases/refused-cuda-arguments.ab" -o "$out/refused-cuda-arguments" --fast --no-cache > "$out/refused-cuda-arguments.log" 2>&1 ||
    status=$?
[[ $status != 0 ]] || fail "refused-cuda-arguments built"
for name in 'CudaKernelArguments($|[^.])' 'CudaKernelArguments\.words'; do
    grep -E "error\[E_SEMANTIC\]: native\.trust:$name" "$out/refused-cuda-arguments.log" > /dev/null ||
        fail "refused-cuda-arguments: no native.trust error for $name: $(head -3 "$out/refused-cuda-arguments.log")"
done

# The CPU backend's launch state (shared-memory slot addresses) is private to abla/kernel.
status=0
"$compiler" --diagnostic-format=legacy build "$cases/refused-cpu-state.ab" -o "$out/refused-cpu-state" --fast --no-cache > "$out/refused-cpu-state.log" 2>&1 || status=$?
[[ $status != 0 ]] || fail "refused-cpu-state built"
grep -q "error\[E_SEMANTIC\]: name\.private:kernelCpuState" "$out/refused-cpu-state.log" ||
    fail "refused-cpu-state: no name.private error naming kernelCpuState: $(head -3 "$out/refused-cpu-state.log")"

# A shared-memory count that wraps when multiplied by the element size stops the CPU backend (it gave a 4-byte buffer claiming 2^62 + 1 elements).
"$compiler" --diagnostic-format=legacy build "$cases/shared-count.ab" -o "$out/shared-count" --fast --no-cache > "$out/shared-count.log" 2>&1 ||
    fail "shared-count did not build: $(head -4 "$out/shared-count.log")"
status=0
"$out/shared-count" > "$out/shared-count.out" 2>&1 || status=$?
[[ $status != 0 ]] && grep -q "shared-count: in range ok" "$out/shared-count.out" &&
    grep -q "kernelShared: a group's shared memory has 0 to 1048576 elements" "$out/shared-count.out" &&
    ! grep -q "was accepted" "$out/shared-count.out" ||
    fail "shared-count: the huge count was not stopped (exit $status): $(head -4 "$out/shared-count.out")"

# The unchecked fast path (#143): refused outside trusted code, and stopped on the CPU backend past the end.
status=0
"$compiler" --diagnostic-format=legacy build "$cases/refused-unchecked.ab" -o "$out/refused-unchecked" --fast --no-cache > "$out/refused-unchecked.log" 2>&1 ||
    status=$?
[[ $status != 0 ]] || fail "refused-unchecked built"
grep -q "error\[E_SEMANTIC\]: native\.trust:.*loadUnchecked" "$out/refused-unchecked.log" ||
    fail "refused-unchecked: no native.trust error naming loadUnchecked: $(head -3 "$out/refused-unchecked.log")"
status=0
"$compiler" --diagnostic-format=legacy build "$cases/refused-unchecked-wide.ab" -o "$out/refused-unchecked-wide" --fast --no-cache > "$out/refused-unchecked-wide.log" 2>&1 ||
    status=$?
[[ $status != 0 ]] || fail "refused-unchecked-wide built"
grep -q "error\[E_SEMANTIC\]: native\.trust:.*loadU32x4Aligned" "$out/refused-unchecked-wide.log" ||
    fail "refused-unchecked-wide: no native.trust error naming loadU32x4Aligned: $(head -3 "$out/refused-unchecked-wide.log")"
grep -q "error\[E_SEMANTIC\]: native\.trust:.*store4Aligned" "$out/refused-unchecked-wide.log" ||
    fail "refused-unchecked-wide: no native.trust error naming store4Aligned: $(head -3 "$out/refused-unchecked-wide.log")"
"$compiler" --diagnostic-format=legacy build "$cases/unchecked-cpu.ab" -o "$out/unchecked-cpu" --fast --no-cache > "$out/unchecked-cpu.log" 2>&1 ||
    fail "unchecked-cpu did not build: $(head -4 "$out/unchecked-cpu.log")"
status=0
"$out/unchecked-cpu" > "$out/unchecked-cpu.out" 2>&1 || status=$?
[[ $status != 0 ]] && grep -q "unchecked-cpu: in bounds ran" "$out/unchecked-cpu.out" &&
    grep -q "loadUnchecked: index 8 outside a buffer of 8" "$out/unchecked-cpu.out" &&
    ! grep -q "past the end ran" "$out/unchecked-cpu.out" ||
    fail "unchecked-cpu: the CPU backend did not stop past the end (exit $status): $(cat "$out/unchecked-cpu.out")"
# An index near 2^63 stops each one-load form with its panic, not a fault at a wrapped address (64's review).
"$compiler" --diagnostic-format=legacy build "$cases/aligned-wrap.ab" -o "$out/aligned-wrap" --fast --no-cache > "$out/aligned-wrap.log" 2>&1 ||
    fail "aligned-wrap did not build: $(head -4 "$out/aligned-wrap.log")"
for load in load4Aligned loadU32x4Aligned-words loadU16Aligned loadU32Aligned loadU32x4Aligned store4Aligned; do
    status=0
    "$out/aligned-wrap" "$load" > "$out/aligned-wrap-$load.out" 2>&1 || status=$?
    [[ $status == 101 ]] && grep -q "${load%-words}: index 922337203685477580[0-9] outside a buffer" "$out/aligned-wrap-$load.out" ||
        fail "aligned-wrap $load: no panic for an index near 2^63 (exit $status): $(head -3 "$out/aligned-wrap-$load.out")"
done

# The CUDA program as an object on every machine (no libcuda needed): its PTX, a long text that more than one function
# holds, must survive the backend's per-function memory reset (#1306: the root plan read it after the reset had freed it).
"$compiler" build --project tests/cases/kernel-cuda --emit object -o "$out/kernel-cuda.o" --fast --no-cache \
    > "$out/kernel-cuda-object.log" 2>&1 || fail "kernel-cuda did not build as an object: $(tail -4 "$out/kernel-cuda-object.log")"

cuda="skipped (no libcuda.so on this machine)"
library=""
for directory in /run/opengl-driver/lib /usr/lib/x86_64-linux-gnu /usr/lib64 /usr/lib; do
    [[ -z $library && -e $directory/libcuda.so ]] && library=$directory
done
if [[ -n $library ]]; then
    LIBRARY_PATH=$library${LIBRARY_PATH:+:$LIBRARY_PATH} "$compiler" build --project tests/cases/kernel-cuda \
        -o "$out/kernel-cuda" --fast --no-cache > "$out/kernel-cuda.log" 2>&1 ||
        fail "kernel-cuda did not build: $(head -4 "$out/kernel-cuda.log")"
    status=0
    LD_LIBRARY_PATH=$library flock /tmp/abla-grad-gpu.lock timeout 120 "$out/kernel-cuda" > "$out/kernel-cuda.out" 2>&1 ||
        status=$?
    [[ $status == 0 ]] || fail "kernel-cuda exited $status: $(cat "$out/kernel-cuda.out")"
    if grep -q 'skipped' "$out/kernel-cuda.out"; then
        cuda=$(cat "$out/kernel-cuda.out")
    else
        grep -q "GPU equal to CPU true" "$out/kernel-cuda.out" && grep -q "within 1e-5 of CPU true" "$out/kernel-cuda.out" &&
            grep -q "on the GPU and the CPU true" "$out/kernel-cuda.out" &&
            grep -q "within 1e-5 of the CPU true" "$out/kernel-cuda.out" && grep -q "matvecQ8: .* true" "$out/kernel-cuda.out" &&
            grep -q "kernelExp: .*: true" "$out/kernel-cuda.out" && grep -q "kernelTanh: .*: true" "$out/kernel-cuda.out" && grep -q "kernelSigmoid: .*: true" "$out/kernel-cuda.out" && grep -q "decimal f64 literals: .* true" "$out/kernel-cuda.out" && grep -q "pick4: .* true" "$out/kernel-cuda.out" && grep -q "quad4: .* true" "$out/kernel-cuda.out" && grep -q "words4: .* true" "$out/kernel-cuda.out" && grep -q "floats4: .* true" "$out/kernel-cuda.out" &&grep -q "pairs2: .* true" "$out/kernel-cuda.out" &&
            grep -q "matvecQ8Fast: .* true" "$out/kernel-cuda.out" && grep -q "atomics: .* true" "$out/kernel-cuda.out" && grep -q "shuffle: .* true" "$out/kernel-cuda.out" && grep -q "subgroups: .* true" "$out/kernel-cuda.out" && grep -q "msl references: .* true" "$out/kernel-cuda.out" && grep -q "arrays: .* true, in registers true" "$out/kernel-cuda.out" && grep -q "launch: .* true" "$out/kernel-cuda.out" && grep -q "intrinsics: .* true" "$out/kernel-cuda.out" && grep -q "streams: .* true" "$out/kernel-cuda.out" && grep -q "mma: .* true $" "$out/kernel-cuda.out" && grep -q "tiles: .*: true$" "$out/kernel-cuda.out" &&
            grep -q "launch guards: .* true" "$out/kernel-cuda.out" && grep -q "edge indices: .* true" "$out/kernel-cuda.out" &&
            grep -q "half: .* match (any NaN for f16 widening): true" "$out/kernel-cuda.out" ||
            fail "kernel-cuda: $(cat "$out/kernel-cuda.out")"
        cuda="vadd, the NVFP4 and Q8_0 matvecs (and Q8_0 on the unchecked fast path), rmsnorm (shared memory, barriers), kernelExp, kernelTanh, kernelSigmoid, decimal f64 literals, the buffer edges and the half-precision conversions agree on the GPU and the CPU, and the tile GEMMs match an FP64 product"
    fi
fi

# The CPU-thread runner (tools/msl/cpu/metal_stdlib): msl-run's MSL as C++ on one thread per lane, its driver
# (msl-run.cpp) packing each <name>_args struct as the host does and comparing every buffer with msl-run's expected
# results, and msl-subgroup's kernels and diverge with the GPU's (kernel-cuda's "// msl" lines) where it ran. Its build
# (a static libstdc++, -pthread) and GNU timeout are Linux's: elsewhere it is skipped.
if command -v clang++ > /dev/null 2>&1 && [[ $(uname -s) != Linux ]]; then
    msl="$msl; the CPU-thread runner skipped (it runs on Linux only, not on $(uname -s))"
elif command -v clang++ > /dev/null 2>&1; then
    runner=(clang++ -std=c++20 -O1 -DABLA_MSL_CHECK -Wno-unknown-attributes -Wno-unused-command-line-argument
        -I "$root/tools/msl/cpu")
    # A threadgroup barrier needs every thread of the group: msl-barrier.cpp's hand-written kernels finish when all reach
    # it, and fail the run when a thread returns before the others reach it or while they wait in it. The kernels make
    # each order by waiting on the group's own counts, so each run gives its own diagnostic; a few runs each.
    "${runner[@]}" "$cases/msl-barrier.cpp" -o "$out/msl-barrier" -pthread -static-libstdc++ > "$out/msl-barrier.log" 2>&1 ||
        fail "msl-barrier: the runner's barrier test did not build: $(grep -A2 error "$out/msl-barrier.log" | head -12)"
    timeout 60 "$out/msl-barrier" complete > "$out/msl-barrier-complete.out" 2>&1 &&
        grep -q ": true$" "$out/msl-barrier-complete.out" || fail "msl-barrier complete: $(cat "$out/msl-barrier-complete.out")"
    for run in 1 2 3 4 5; do
        for early in "early-first:after thread 0 returned from the kernel" "early-last:thread 0 returned from the kernel while"; do
            IFS=: read -r name expected <<< "$early"
            status=0
            timeout 60 "$out/msl-barrier" "$name" > "$out/msl-barrier-$name.out" 2>&1 || status=$?
            [[ $status == 3 ]] && grep -q "$expected" "$out/msl-barrier-$name.out" ||
                fail "msl-barrier $name (run $run): the runner did not fail a barrier a returned thread never reaches with its diagnostic (exit $status): $(cat "$out/msl-barrier-$name.out")"
        done
    done
    # A kernel of an aliased import has its module's prefix in its name: the driver calls it by its short one.
    sed -n 's/^kernel void \(__abla_module_[0-9a-f]*__\)\([A-Za-z0-9_]*\)(.*/#define \2 \1\2\n#define \2_args \1\2_args/p' \
        "$out/msl-run.metal" > "$out/msl-run-names.h"
    "${runner[@]}" -I "$out" "$cases/msl-run.cpp" -o "$out/msl-run-cpu" -pthread -static-libstdc++ > "$out/msl-run-cpu.log" 2>&1 ||
        fail "msl-run: the runner did not build: $(grep -A2 error "$out/msl-run-cpu.log" | head -12)"
    gpu=""
    [[ -f $out/kernel-cuda.out ]] && grep -q "^msl references: .* true$" "$out/kernel-cuda.out" && gpu=$out/kernel-cuda.out
    status=0
    timeout 300 "$out/msl-run-cpu" "$out/msl-run.metal" ${gpu:+"$gpu"} > "$out/msl-run.out" 2>&1 || status=$?
    [[ $status == 0 ]] || fail "msl-run exited $status: $(grep -v ': agree' "$out/msl-run.out" | head -20)"
    sed 's/^/kernels: /' "$out/msl-run.out"
    msl="$msl and the CPU-thread runner agrees (its barrier needs every thread): $(grep -E '^msl-run( \(GPU\))?: ' "$out/msl-run.out" | tr '\n' ' ')"
    [[ -n $gpu ]] || msl="$msl(the subgroup kernels skipped: no GPU results)"
fi
echo "kernels: the NVFP4 matvec kernel matches its reference on the CPU; the half-precision conversions give CUDA C's bits on the CPU; the tile GEMMs match an FP64 product on the CPU, a tile's elements are opaque and a literal tile stride below 8 (as the int it is) is refused; a string, recursion, a result, native code and an untrusted unchecked load are refused; the CPU backend stops an unchecked load past the end and keeps dynamic shared memory alive past its launch; Metal: kernelMsl()'s goldens hold, its manifest lines match kernelPtx()'s, its refusals name their feature and source line and the emitted wrapping hash matches the CPU's; MSL on Linux: $msl; CUDA: $cuda"

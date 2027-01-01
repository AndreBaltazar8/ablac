#!/usr/bin/env bash
# Build the Wasm fixtures and run their scenarios in Node and Chrome when available.
set -euo pipefail

compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$project_root"

cases=tests/cases/wasm-threads
output_directory=build/wasm-threads
mkdir -p "$output_directory"
rm -f "$output_directory/harness.wasm"
"$compiler" build "$cases/build.ab" -o "$output_directory/build-driver"
"$output_directory/build-driver"
cp "$cases/"*.mjs "$output_directory/"

node tools/wasm-threads/node.mjs "$output_directory/scenario.mjs"
worker_cases=tests/cases/wasm-worker-loader
worker_output=build/wasm-worker-loader
mkdir -p "$worker_output"
rm -f "$worker_output"/{abla-worker.wasm,abla-worker.mjs,abla-worker-entry.mjs,stateful.wasm}
"$compiler" build "$worker_cases/build.ab" -o "$worker_output/build-driver"
"$worker_output/build-driver"
"$compiler" build "$worker_cases/build-stateful.ab" -o "$worker_output/stateful-driver"
"$worker_output/stateful-driver"
"$compiler" build "$worker_cases/stateful.ab" -o "$worker_output/stateful"
"$worker_output/stateful"
cp "$worker_cases/scenario.mjs" "$worker_output/"
node tools/wasm-threads/node.mjs "$worker_output/scenario.mjs"

export ABLA_CACHE_DIR="$PWD/$output_directory/cache"
for profile in fast release; do
    flags=()
    [[ $profile == release ]] || flags+=(--fast)
    eh="$output_directory/shared-eh-$profile"
    "$compiler" build "$cases/shared-eh.ab" --target wasm32-wasi-threads --stdlib-internals \
        --no-debug --no-cache "${flags[@]}" -o "$eh.wasm"
    llvm-objdump -d "$eh.wasm" > "$eh.dis"
    grep -Eq '^[[:space:]]*[[:xdigit:]]+:.*[[:space:]]try([[:space:]]|$)' "$eh.dis"
    grep -Eq '^[[:space:]]*[[:xdigit:]]+:.*[[:space:]]catch_all([[:space:]]|$)' "$eh.dis"
    grep -Fq 'i64.atomic.rmw.add' "$eh.dis"
    for fixture in stm-plain-eh stm-nested-unwind; do
        stm="$output_directory/$fixture-$profile"
        "$compiler" build "$cases/$fixture.ab" --target wasm32-wasi-threads --stdlib-internals \
            --no-debug --no-cache "${flags[@]}" -o "$stm.wasm"
        llvm-objdump -d "$stm.wasm" > "$stm.dis"
        grep -Eq '^[[:space:]]*[[:xdigit:]]+:.*[[:space:]]try([[:space:]]|$)' "$stm.dis"
        grep -Eq '^[[:space:]]*[[:xdigit:]]+:.*[[:space:]]catch_all([[:space:]]|$)' "$stm.dis"
        grep -Fq 'i64.atomic.rmw.add' "$stm.dis"
    done
    "$compiler" build "$cases/shared.ab" --target wasm32-wasi-threads --no-debug \
        "${flags[@]}" -o "$output_directory/shared-$profile.wasm"
    "$compiler" build "$cases/shared-tls.ab" --target wasm32-wasi-threads --stdlib-internals \
        --no-debug "${flags[@]}" -o "$output_directory/shared-tls-$profile.wasm"
    "$compiler" build "$cases/atomics.ab" --target wasm32-wasi-threads --stdlib-internals \
        --no-debug "${flags[@]}" -o "$output_directory/atomics-$profile.wasm"
    "$compiler" build "$cases/page-main-wait.ab" --target wasm32-wasi-threads --stdlib-internals \
        --no-debug "${flags[@]}" -o "$output_directory/page-main-wait-$profile.wasm"
    "$compiler" build "$cases/futex.ab" --target wasm32-wasi-threads --stdlib-internals \
        --no-debug "${flags[@]}" -o "$output_directory/futex-$profile.wasm"
    ABLA_WASM_STACK_BYTES=4194304 \
        "$compiler" build "$cases/stm-state.ab" --target wasm32-wasi-threads --stdlib-internals \
        --no-debug "${flags[@]}" -o "$output_directory/stm-state-$profile.wasm"
done
"$compiler" build "$cases/shared-tls.ab" --target wasm32-wasi-threads --stdlib-internals \
    --fast -g --no-cache -o "$output_directory/shared-tls-debug.wasm"
grep -Fq 'shared-tls.ab' "$output_directory/shared-tls-debug.wasm.map"
# SIMD adds to the thread features: the waits and the atomic instructions are still there.
"$compiler" build "$cases/atomics.ab" --target wasm32-wasi-threads --stdlib-internals \
    --no-debug --no-cache --wasm-simd128 -o "$output_directory/atomics-simd.wasm"
llvm-objdump -d "$output_directory/atomics-simd.wasm" > "$output_directory/atomics-simd.dis"
grep -Fq 'i64.atomic.rmw.add' "$output_directory/atomics-simd.dis"
ABLA_LLVM_OUT_OF_PROCESS=1 "$compiler" build "$cases/atomics.ab" --target wasm32-wasi-threads \
    --stdlib-internals --fast --no-debug -o "$output_directory/atomics-external.wasm"
ABLA_CODEGEN_UNITS=2 ABLA_CODEGEN_UNITS_MINIMUM=1 "$compiler" build "$cases/atomics.ab" \
    --target wasm32-wasi-threads --stdlib-internals --fast --no-debug -o "$output_directory/atomics-units.wasm"
if "$compiler" build "$cases/atomics.ab" --target wasm32-wasi --stdlib-internals --fast \
    -o "$output_directory/atomics-unshared.wasm" > "$output_directory/atomics-unshared.log" 2>&1; then
    echo "wasm threads: unshared target accepted threaded intrinsics" >&2
    exit 1
fi
grep -q 'requires --target wasm32-wasi-threads' "$output_directory/atomics-unshared.log"


custom="$output_directory/custom"
mkdir -p "$custom"
cp "$cases/shared.ab" "$custom/main.ab"
printf 'wasmSharedMemoryMaxBytes = 8388608\nwasmThreadStackBytes = 65536\n' > "$custom/abla.toml"
"$compiler" build "$custom/main.ab" --target wasm32-wasi-threads --fast --no-debug \
    -o "$output_directory/shared-custom.wasm"
cp "$output_directory/shared-custom.wasm" "$custom/cold.wasm"
"$compiler" build "$custom/main.ab" --target wasm32-wasi-threads --fast --no-debug \
    -o "$output_directory/shared-custom.wasm"
cmp "$custom/cold.wasm" "$output_directory/shared-custom.wasm"
for invalid in 65537 4295032832; do
    printf 'wasmSharedMemoryMaxBytes = %s\n' "$invalid" > "$custom/abla.toml"
    if "$compiler" build "$custom/main.ab" --target wasm32-wasi-threads --fast \
        -o "$custom/invalid.wasm" > "$custom/invalid.log" 2>&1; then
        echo "wasm threads: accepted invalid memory maximum $invalid" >&2
        exit 1
    fi
    grep -q 'E_WASM_SHARED_MEMORY_MAX' "$custom/invalid.log"
done
for invalid in 'wasmThreadStackSlots = 0' 'wasmThreadStackBytes = 65537' 'wasmThreadStackSlots = 64'; do
    printf '%s\n' "$invalid" > "$custom/abla.toml"
    if "$compiler" build "$custom/main.ab" --target wasm32-wasi-threads --fast --no-debug \
        -o "$custom/invalid.wasm" > "$custom/invalid.log" 2>&1; then
        echo "wasm threads: accepted invalid stack reservation $invalid" >&2
        exit 1
    fi
    grep -q 'E_WASM_THREAD_STACK' "$custom/invalid.log"
done

# The fixture carves its worker stacks from this linker reservation.
ABLA_KEEP_LLVM_TEXT=1 ABLA_WASM_STACK_BYTES=4194304 \
    "$compiler" build "$cases/heap.ab" --target wasm32-wasi-threads --stdlib-internals \
    --fast --no-debug --no-cache -o "$output_directory/heap.wasm"
node tools/check-heap-lock-polls.mjs "$output_directory/heap.wasm.ll" wasm
ABLA_KEEP_LLVM_TEXT=1 "$compiler" build tests/cases/gc-lazy/churn.ab \
    --fast --no-debug --no-cache -o "$output_directory/heap-native"
node tools/check-heap-lock-polls.mjs "$output_directory/heap-native.ll" native

# Use the same stack reservation for the registry fixture's worker stacks and TLS.
ABLA_WASM_STACK_BYTES=4194304 \
    "$compiler" build "$cases/collector-registry.ab" --target wasm32-wasi-threads --stdlib-internals \
    --fast --no-debug -o "$output_directory/collector-registry.wasm"
for fixture in collector-loop collector-recursion; do
    for target in wasm32-wasi wasm32-wasi-threads; do
        ABLA_KEEP_LLVM_TEXT=1 "$compiler" build "$cases/$fixture.ab" --target "$target" \
            --fast --no-debug --no-cache -o "$output_directory/$fixture-$target.wasm"
    done
    if rg -q 'call .*@abla_runtime_memory_pressure_loop' "$output_directory/$fixture-wasm32-wasi.wasm.ll"; then
        echo "wasm threads: the ordinary target gained a rendezvous safepoint" >&2
        exit 1
    fi
    threaded="$output_directory/$fixture-wasm32-wasi-threads.wasm.ll"
    rg -q 'call .*@abla_runtime_memory_pressure_loop' "$threaded"
    if [[ $fixture == collector-recursion ]]; then
        [[ $(rg -c 'call .*@abla_runtime_memory_pressure_loop' "$threaded") -ge 2 ]]
    fi
done
node tools/wasm-threads/node.mjs "$output_directory/collector-registry.mjs"

# An arbitrary host import can re-enter Wasm even when its spelling names a native blocking call.
opaque_import="$output_directory/collector-opaque-host.wasm"
ABLA_KEEP_LLVM_TEXT=1 "$compiler" build "$cases/collector-opaque-host.ab" \
    --target wasm32-wasi-threads --fast --no-debug --no-cache -o "$opaque_import"
grep -Fq 'call i32 @read()' "$opaque_import.ll"
if grep -Eq 'call .*@abla_runtime_native_(enter|leave)' "$opaque_import.ll"; then
    echo "wasm threads: an unaudited host import publishes a blocked collector slot" >&2
    exit 1
fi

node tools/wasm-threads/node.mjs "$output_directory/shared.mjs"
node tools/wasm-threads/node.mjs "$output_directory/stm-eh.mjs"
node tools/wasm-threads/node.mjs "$output_directory/atomics.mjs"
node tools/wasm-threads/node.mjs "$output_directory/heap.mjs"
node tools/wasm-threads/node.mjs "$output_directory/futex.mjs"
node tools/wasm-threads/node.mjs "$output_directory/stm-state.mjs"
cases=tests/cases/wasm-worker-lifecycle
rm -f "$worker_output/lifecycle.wasm"
"$compiler" build "$cases/build.ab" -o "$worker_output/lifecycle-driver"
"$worker_output/lifecycle-driver"
cp "$cases/"*.mjs "$worker_output/"
node tools/wasm-threads/node.mjs "$worker_output/scenario-lifecycle.mjs"

cases=tests/cases/wasm-worker-bytes
byte_output=build/wasm-worker-bytes
mkdir -p "$byte_output"
rm -f "$byte_output"/{abla-worker.wasm,abla-worker.mjs,abla-worker-entry.mjs,abla-worker.d.mts,.abla-worker-bridge.ab}
"$compiler" build "$cases/build.ab" -o "$byte_output/build-driver"
"$byte_output/build-driver"
grep -Fq 'readonly "vertices": Uint8Array' "$byte_output/abla-worker.d.mts"
if "$compiler" build "$cases/homonym.ab" -o "$byte_output/homonym-driver" > "$byte_output/homonym.log" 2>&1; then
    echo 'wasm worker bytes: a user class named ByteBuffer was accepted as the stdlib byte type' >&2
    exit 1
fi
grep -Fq 'unsupported Wasm worker type at job.handle: any' "$byte_output/homonym.log"
cp "$cases/scenario.mjs" "$byte_output/"
node tools/wasm-threads/node.mjs "$byte_output/scenario.mjs"

cases=tests/cases/wasm-worker-codecs
codec_output=build/wasm-worker-codecs
mkdir -p "$codec_output"
rm -f "$codec_output"/{abla-worker.wasm,abla-worker.mjs,abla-worker-entry.mjs,abla-worker.d.mts,.abla-worker-bridge.ab}
"$compiler" build "$cases/build.ab" -o "$codec_output/build-driver"
"$codec_output/build-driver"
if "$compiler" build "$cases/unsupported.ab" -o "$codec_output/unsupported-driver" > "$codec_output/unsupported.log" 2>&1; then
    echo 'wasm worker codecs: an unsupported nested type was accepted' >&2
    exit 1
fi
grep -Fq 'unsupported Wasm worker type at job.nested.values[]: any' "$codec_output/unsupported.log"
cp "$cases/scenario.mjs" "$codec_output/"
node tools/wasm-threads/node.mjs "$codec_output/scenario.mjs"

cases=tests/cases/wasm-threaded-page
page_output=build/wasm-threaded-page
mkdir -p "$page_output"
rm -f "$page_output"/{abla-worker.mjs,abla-thread-page.mjs}
"$compiler" build "$cases/build.ab" -o "$page_output/build-driver"
"$page_output/build-driver"
cp "$cases/"*.mjs "$page_output/"
node tools/wasm-threads/node.mjs "$page_output/scenario.mjs"
node tools/wasm-threads/node.mjs "$page_output/scenario-wasi.mjs"

cases=tests/cases/wasm-threaded-scheduler
scheduler_output=build/wasm-threaded-scheduler
mkdir -p "$scheduler_output"
"$compiler" build "$cases/build.ab" -o "$scheduler_output/build-driver"
"$scheduler_output/build-driver"
"$compiler" build "$cases/jobs.ab" \
    --target wasm32-wasi-threads --stdlib-internals --fast --no-debug -o "$scheduler_output/jobs.wasm"
"$compiler" build "$cases/thread.ab" \
    --target wasm32-wasi-threads --stdlib-internals --fast --no-debug -o "$scheduler_output/thread.wasm"
for profile in fast release; do
    flags=()
    if [[ $profile == fast ]]; then flags+=(--fast); fi
    "$compiler" build "$cases/shared-weak.ab" \
        --target wasm32-wasi-threads --no-debug "${flags[@]}" -o "$scheduler_output/shared-weak-$profile.wasm"
done
"$compiler" build tests/cases/wasm-threads/a4-heap-lock.ab \
    --target wasm32-wasi-threads --stdlib-internals --fast --no-debug -o "$scheduler_output/a4-heap-lock.wasm"
for profile in fast release; do
    flags=()
    [[ $profile == release ]] || flags+=(--fast)
    "$compiler" build "$cases/rendezvous.ab" --target wasm32-wasi-threads --stdlib-internals \
        --no-debug "${flags[@]}" -o "$scheduler_output/rendezvous-$profile.wasm"
    ABLA_KEEP_LLVM_TEXT=1 "$compiler" build "$cases/parked-read.ab" --target wasm32-wasi-threads --stdlib-internals \
        --no-debug "${flags[@]}" -o "$scheduler_output/parked-read-$profile.wasm"
    # Reclaimed bytes can still have their old contents. Check each caller's
    # published frame independently of the values it reads after waking.
    for reader in rawReader directReader; do
        awk -v reader="$reader" '
            /^define / { attr = $(NF - 1) }
            /call void @abla_runtime_roots_push/ { rooted[attr] = 1 }
            /^attributes / && index($0, "__" reader "\"") { found = rooted[$2] }
            END { exit !found }
        ' "$scheduler_output/parked-read-$profile.wasm.ll" || {
            echo "wasm threads: $reader lacks a root frame in $profile" >&2
            exit 1
        }
    done
    "$compiler" build "$cases/shared-gc.ab" --target wasm32-wasi-threads --stdlib-internals \
        --no-debug "${flags[@]}" -o "$scheduler_output/shared-gc-$profile.wasm"
    ABLA_KEEP_LLVM_TEXT=1 "$compiler" build "$cases/shared-array-cache.ab" --target wasm32-wasi-threads --stdlib-internals \
        --no-debug "${flags[@]}" -o "$scheduler_output/shared-array-cache-$profile.wasm"
    if [[ $profile == fast ]]; then
        node tools/check-heap-lock-polls.mjs "$scheduler_output/shared-array-cache-fast.wasm.ll" array-cache
    fi
    "$compiler" build "$cases/stm-retry-parking.ab" --target wasm32-wasi-threads --stdlib-internals \
        --no-debug "${flags[@]}" -o "$scheduler_output/stm-retry-parking-$profile.wasm"
    for fixture in stm-threaded stm-lone-retry; do
        stm="$scheduler_output/$fixture-$profile"
        "$compiler" build "$cases/$fixture.ab" --target wasm32-wasi-threads --stdlib-internals \
            --no-debug "${flags[@]}" -o "$stm.wasm"
        llvm-objdump -d "$stm.wasm" > "$stm.dis"
        grep -Eq '^[[:space:]]*[[:xdigit:]]+:.*[[:space:]]try([[:space:]]|$)' "$stm.dis"
    done
    for fixture in wasi-retained wasi-clock wasi-time wasi-unsupported; do
        "$compiler" build "$cases/$fixture.ab" --target wasm32-wasi-threads \
            --no-debug "${flags[@]}" -o "$scheduler_output/$fixture-$profile.wasm"
    done
done
cp "$cases/"*.mjs "$scheduler_output/"
node tools/wasm-threads/node.mjs "$scheduler_output/scenario.mjs"
node tools/wasm-threads/node.mjs "$scheduler_output/thread.mjs"
node tools/wasm-threads/node.mjs "$scheduler_output/rendezvous.mjs"
node tools/wasm-threads/node.mjs "$scheduler_output/parked-read.mjs"
node tools/wasm-threads/node.mjs "$scheduler_output/shared-gc.mjs"
node tools/wasm-threads/node.mjs "$scheduler_output/shared-array-cache.mjs"
node tools/wasm-threads/node.mjs "$scheduler_output/stm-retry-parking.mjs"
node tools/wasm-threads/node.mjs "$scheduler_output/stm-threaded.mjs"
node tools/wasm-threads/node.mjs "$scheduler_output/wasi-imports.mjs"
node tools/wasm-threads/node.mjs "$scheduler_output/shared-weak.mjs"
# Node exposes asynchronous worker exit even when the owner dies holding a Wasm lock.
node tools/wasm-threads/node.mjs "$scheduler_output/heap-loss.mjs"

cases=tests/cases/wasm-page-main
page_main_output=build/wasm-page-main
mkdir -p "$page_main_output"
"$compiler" build "$cases/build.ab" --stdlib-internals -o "$page_main_output/build-driver"
"$page_main_output/build-driver"
"$compiler" build "$cases/build-release.ab" --stdlib-internals -o "$page_main_output/release-driver"
"$page_main_output/release-driver"
for profile in fast release; do
    "$compiler" build "$cases/collector-$profile.ab" --stdlib-internals -o "$page_main_output/collector-$profile-driver"
    "$page_main_output/collector-$profile-driver"
done
cp "$cases/"*.mjs "$page_main_output/"

for name in google-chrome google-chrome-stable chromium chromium-browser; do
    if chrome=$(command -v "$name"); then
        node tools/wasm-threads/browser.mjs "$chrome" "$output_directory" scenario.mjs
        node tools/wasm-threads/browser.mjs "$chrome" "$output_directory" shared.mjs
        node tools/wasm-threads/browser.mjs "$chrome" "$output_directory" stm-eh.mjs
        node tools/wasm-threads/browser.mjs "$chrome" "$worker_output" scenario.mjs --no-isolation
        node tools/wasm-threads/browser.mjs "$chrome" "$output_directory" atomics.mjs
        node tools/wasm-threads/browser.mjs "$chrome" "$output_directory" page-main-wait.mjs --page-host
        node tools/wasm-threads/browser.mjs "$chrome" "$output_directory" heap.mjs
        node tools/wasm-threads/browser.mjs "$chrome" "$output_directory" collector-registry.mjs
        node tools/wasm-threads/browser.mjs "$chrome" "$output_directory" futex.mjs
        node tools/wasm-threads/browser.mjs "$chrome" "$output_directory" stm-state.mjs
        node tools/wasm-threads/browser.mjs "$chrome" "$worker_output" scenario-lifecycle.mjs --no-isolation
        node tools/wasm-threads/browser.mjs "$chrome" "$byte_output" scenario.mjs --no-isolation
        node tools/wasm-threads/browser.mjs "$chrome" "$codec_output" scenario.mjs --no-isolation
        node tools/wasm-threads/browser.mjs "$chrome" "$page_output" scenario.mjs --page-host
        node tools/wasm-threads/browser.mjs "$chrome" "$page_output" scenario-wasi.mjs --page-host
        node tools/wasm-threads/browser.mjs "$chrome" "$page_output" scenario.mjs --page-host --no-isolation
        node tools/wasm-threads/browser.mjs "$chrome" "$scheduler_output" scenario.mjs --page-host
        node tools/wasm-threads/browser.mjs "$chrome" "$scheduler_output" thread.mjs --page-host
        node tools/wasm-threads/browser.mjs "$chrome" "$scheduler_output" rendezvous.mjs --page-host
        node tools/wasm-threads/browser.mjs "$chrome" "$scheduler_output" parked-read.mjs --page-host
        node tools/wasm-threads/browser.mjs "$chrome" "$scheduler_output" shared-gc.mjs --page-host
        node tools/wasm-threads/browser.mjs "$chrome" "$scheduler_output" shared-array-cache.mjs --page-host
        node tools/wasm-threads/browser.mjs "$chrome" "$scheduler_output" stm-retry-parking.mjs --page-host
        node tools/wasm-threads/browser.mjs "$chrome" "$scheduler_output" stm-threaded.mjs --page-host
        node tools/wasm-threads/browser.mjs "$chrome" "$scheduler_output" wasi-imports.mjs --page-host
        node tools/wasm-threads/browser.mjs "$chrome" "$scheduler_output" shared-weak.mjs --page-host
        node tools/wasm-threads/browser.mjs "$chrome" "$page_main_output" scenario.mjs --page-host
        node tools/wasm-threads/browser.mjs "$chrome" "$page_main_output" scenario.mjs --page-host --no-isolation
        node tools/wasm-threads/browser.mjs "$chrome" "$page_main_output" contention.mjs --page-host
        node tools/wasm-threads/browser.mjs "$chrome" "$page_main_output" collector.mjs --page-host
        exit
    fi
done
echo "wasm threads: Chrome smoke skipped: no Chrome or Chromium found on PATH"

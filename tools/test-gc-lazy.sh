#!/usr/bin/env bash
# The lazy sweep (host.ab): in a release hosted Linux program (background freeing by default), a collection the allocation
# started ends after its mark, and safe points sweep afterwards. tests/cases/gc-lazy/churn.ab runs survivors, garbage, a
# checkpoint and reset, live-byte reads and two threads through it. The trace shows lazy sweeps, most of them done before the
# next collection; the output is the same with the eager sweep (ABLA_GC_BACKGROUND=0), with four mark threads, and with
# every freed block poisoned (a survivor the sweep freed would read the poison). The WebAssembly collector's lazy sweep
# agrees with an instance that never collects.
set -euo pipefail
# Programs built without --fast must be release builds: a --fast one has no background collector, which the lazy sweep needs.
unset ABLA_TEST_FAST_BUILDS
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
[[ $(uname -s) == Linux && $(uname -m) == x86_64 ]] || { echo 'gc lazy: x86-64 Linux only'; exit 0; }
out=build/gc-lazy
rm -rf "$out"
mkdir -p "$out"
fail() { echo "gc lazy: $1" >&2; exit 1; }

"$compiler" build tests/cases/gc-lazy/churn.ab -o "$out/churn" --no-cache > "$out/build.log" 2>&1 ||
    { cat "$out/build.log" >&2; fail "churn.ab did not build"; }
# The sweep asks for coming headers early. Nothing else shows a lost prefetch: the program only gets slower.
"$compiler" --emit-llvm tests/cases/gc-lazy/churn.ab > "$out/churn.ll" 2> "$out/churn.ll.log" ||
    { cat "$out/churn.ll.log" >&2; fail "churn.ab has no LLVM output"; }
grep -q 'call void @llvm.prefetch.p0(' "$out/churn.ll" || fail "the sweep does not prefetch"

expected=$(ABLA_GC_BACKGROUND=0 tools/run-limited.sh "$out/churn") || fail "the eager run failed"
[[ $expected == "lazy churn total "*" bounded true" ]] || fail "the eager run printed: $expected"

ABLA_GC_TRACE=1 tools/run-limited.sh "$out/churn" > "$out/lazy.out" 2> "$out/lazy.trace" || fail "the lazy run failed"
[[ $(<"$out/lazy.out") == "$expected" ]] || fail "lazily: $(<"$out/lazy.out"), eagerly: $expected"
lazy=$(grep -c '^gc: lazy sweep, slots ' "$out/lazy.trace" || true)
unfinished=$(grep -c '^gc: lazy sweep unfinished' "$out/lazy.trace" || true)
(( lazy >= 5 )) || fail "only $lazy lazy sweeps"
# The safe points sweep faster than the program allocates: the next collection rarely finds a sweep left to finish (a sweep
# that only an empty free list moves leaves about one in six).
(( unfinished * 10 <= lazy )) || fail "$unfinished of $lazy lazy sweeps were left for the next collection"

for setting in ABLA_GC_WORKERS=4 ABLA_GC_POISON=1; do
    result=$(env "$setting" tools/run-limited.sh "$out/churn") || fail "$setting: the run failed"
    [[ $result == "$expected" ]] || fail "$setting: $result, eagerly: $expected"
done
for profile in fast release; do
    flags=()
    if [[ $profile == fast ]]; then flags+=(--fast); fi
    "$compiler" build tests/cases/gc-lazy/explicit-native.ab -o "$out/explicit-$profile" --no-cache "${flags[@]}" \
        > "$out/explicit-$profile.log" 2>&1 || { cat "$out/explicit-$profile.log" >&2; fail "explicit $profile build"; }
    result=$(ABLA_GC_POISON=1 tools/run-limited.sh "$out/explicit-$profile") || fail "explicit $profile: $result"
done
# Hold a worker outside generated polls until it sees another thread's stop signal, then make it pace freed bytes.
stop_stdlib="$root/$out/stop-stdlib"
cp -a --reflink=auto "$root/stdlib" "$stop_stdlib"
stop_host="$stop_stdlib/abla/runtime/platform/host.ab"
sed -i 's/HostStwWaitMilliseconds(): int = 20$/HostStwWaitMilliseconds(): int = 3000/' "$stop_host"
cat tests/cases/gc-lazy/stop-pace-hook.ab >> "$stop_host"
ABLA_STDLIB="$stop_stdlib" "$compiler" build tests/cases/gc-lazy/stop-pace.ab --stdlib-internals \
    --fast --no-cache -o "$out/stop-pace" > "$out/stop-pace-build.log" 2>&1 ||
    { cat "$out/stop-pace-build.log" >&2; fail "stop-pace.ab did not build"; }
observed=$(env -u ABLA_GC_GROWTH -u ABLA_GC_STRESS tools/run-limited.sh "$out/stop-pace") ||
    fail "pacing during a stop: $observed"
[[ $observed == 'lazy sweep stop: threshold 0' ]] || fail "pacing during a stop: $observed"

# The WebAssembly collector's lazy sweep (tests/cases/gc-lazy/wasm.ab): pressure collections that leave their sweep to the safe
# points, beside an instance that never collects.
"$compiler" build tests/cases/gc-lazy/build-wasm.ab -o "$out/build-wasm" --no-cache > "$out/build-wasm.log" 2>&1 ||
    { cat "$out/build-wasm.log" >&2; fail "the module's driver did not build"; }
"$out/build-wasm" || fail "wasm.ab did not build"
# (A mark that met an object again and traced it again would go round the ring for ever: the timeout fails it.)
wasm=$(timeout 120 node tests/cases/gc-lazy/run-wasm.mjs "$out/lazy.wasm" 400) || fail "WebAssembly: $wasm"
echo "gc lazy: $lazy lazy sweeps ($unfinished left to the next collection), the eager, threaded and poisoned runs agree; ${wasm#gc lazy wasm: }"
for variant in explicit explicit-fast; do
    timeout 120 node tests/cases/gc-lazy/run-explicit.mjs "$out/$variant.wasm"
done

# Run with ABLA_TEST_GC_LAZY_MUTANTS=1 to check that each invariant is observable.
if [[ ${ABLA_TEST_GC_LAZY_MUTANTS:-0} == 1 ]]; then
    mv "$out/explicit.wasm" "$out/explicit-control.wasm"
    for mutation in drain-on-free reuse-unswept-slot; do
        variant="$root/$out/$mutation"
        mkdir -p "$variant"
        cp -a --reflink=auto "$root/stdlib" "$variant/stdlib"
        node - "$variant/stdlib" "$mutation" <<'JS'
const fs = require("fs");
const path = require("path");
const [stdlib, mutation] = process.argv.slice(2);
const platform = path.join(stdlib, "abla/runtime/platform");
const edits = {
    "drain-on-free": [
        ["host.ab", "trusted fun __ablaRuntimeHostFreeUnlocked(address: int): void {",
         "trusted fun __ablaRuntimeHostFreeUnlocked(address: int): void {\n    __ablaRuntimeHostLazyFinish()"],
        ["wasm.ab", "trusted fun __ablaRuntimePlatformFree(address: int): void {",
         "trusted fun __ablaRuntimePlatformFree(address: int): void {\n    __ablaRuntimeWasmLazyFinish()"],
    ],
    "reuse-unswept-slot": [
        ["host.ab", "__ablaRuntimeHostRegistrySlots > __ablaRuntimeHostLazyEnd &&",
         "__ablaRuntimeHostRegistrySlots > 0 &&"],
        ["wasm.ab", "slots > __ablaRuntimeWasmLazyEnd &&", "slots > 0 &&"],
    ],
};
for (const [filename, original, mutated] of edits[mutation]) {
    const file = path.join(platform, filename);
    const text = fs.readFileSync(file, "utf8");
    const parts = text.split(original);
    if (parts.length !== 2) { console.error(file + ": expected one occurrence of " + JSON.stringify(original)); process.exit(1); }
    fs.writeFileSync(file, parts.join(mutated));
}
JS
        expected=-3
        if [[ $mutation == reuse-unswept-slot ]]; then expected=-11; fi
        ABLA_STDLIB="$variant/stdlib" "$compiler" build tests/cases/gc-lazy/explicit-native.ab \
            -o "$variant/native" --no-cache --fast > "$variant/native-build.log" 2>&1 ||
            { cat "$variant/native-build.log" >&2; fail "$mutation native build"; }
        if result=$(tools/run-limited.sh "$variant/native"); then
            fail "$mutation survived natively: $result"
        fi
        [[ $result == "$expected" ]] || fail "$mutation native hit $result, wanted $expected"

        ABLA_STDLIB="$variant/stdlib" "$compiler" build tests/cases/gc-lazy/build-wasm.ab \
            -o "$variant/build-wasm" --no-cache > "$variant/wasm-build.log" 2>&1 ||
            { cat "$variant/wasm-build.log" >&2; fail "$mutation Wasm build"; }
        [[ -s "$out/explicit.wasm" ]] || fail "$mutation produced no Wasm module"
        mv "$out/explicit.wasm" "$variant/explicit.wasm"
        if timeout 120 node tests/cases/gc-lazy/run-explicit.mjs "$variant/explicit.wasm" > "$variant/wasm.log" 2>&1; then
            fail "$mutation survived in Wasm"
        fi
        rg -Fq ": $expected collecting," "$variant/wasm.log" ||
            { cat "$variant/wasm.log" >&2; fail "$mutation Wasm missed the expected assertion"; }
        echo "gc lazy: $mutation rejected on native and Wasm"
    done
    mv "$out/explicit-control.wasm" "$out/explicit.wasm"
fi

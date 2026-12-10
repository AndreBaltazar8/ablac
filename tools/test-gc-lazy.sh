#!/usr/bin/env bash
# The lazy sweep (host.ab): in a release hosted Linux program (background freeing by default), a collection the allocation
# started ends after its mark, and safe points sweep afterwards. tests/cases/gc-lazy/churn.ab runs survivors, garbage, a
# checkpoint and reset, live-byte reads and two threads through it. The trace shows lazy sweeps, most of them done before the
# next collection; the output is the same with the eager sweep (ABLA_GC_BACKGROUND=0), with four mark threads, and with
# every freed block poisoned (a survivor the sweep freed would read the poison). The WebAssembly collector's lazy sweep
# agrees with an instance that never collects.
set -euo pipefail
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

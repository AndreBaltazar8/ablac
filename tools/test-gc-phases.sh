#!/usr/bin/env bash
# The collections' phases in memoryHeapStat 128 to 139 (tests/cases/gc-phases): a native program has them in release and
# --fast builds; a WebAssembly module has them only when its program calls memorySetGcPhaseTiming, which is what makes it
# import the host's clock (a module that never asks imports nothing), and its counts either way.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/gc-phases
rm -rf "$out"
mkdir -p "$out"
fail() { echo "gc phases: $1" >&2; exit 1; }
for mode in "" --fast; do
    "$compiler" build tests/cases/gc-phases/main.ab -o "$out/native" --no-cache $mode > "$out/build.log" 2>&1 ||
        { cat "$out/build.log" >&2; fail "main.ab did not build (${mode:-release})"; }
    result=$(tools/run-limited.sh "$out/native") || fail "native (${mode:-release}): $result"
    [[ $result == "gc phases native: work "*" check 0" ]] || fail "native (${mode:-release}): $result"
done
for module in timed plain; do
    "$compiler" build tests/cases/gc-phases/build-$module.ab -o "$out/build-$module" --no-cache > "$out/build.log" 2>&1 ||
        { cat "$out/build.log" >&2; fail "the $module module's driver did not build"; }
    "$out/build-$module" || fail "the $module module did not build"
done
node "$root/tests/cases/gc-phases/run.mjs" "$out"
echo "gc phases: native release and --fast, and WebAssembly timed on request only"

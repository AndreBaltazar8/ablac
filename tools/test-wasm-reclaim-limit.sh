#!/usr/bin/env bash
# The Wasm runtime lowers its reclaim floor under a small memory limit.
# Check the live limit, reuse across sizes and the work bound on allocation
# misses after eager and lazy sweeps.
set -euo pipefail

compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/wasm-reclaim-limit"
rm -rf "$output_directory"
mkdir -p "$output_directory"
cd "$project_root"

"$compiler" build tests/cases/wasm-reclaim-limit/build.ab \
    -o "$output_directory/build-driver"
"$output_directory/build-driver"
node --disable-wasm-trap-handler tests/cases/wasm-reclaim-limit/run.mjs \
    "$output_directory/limit.wasm"

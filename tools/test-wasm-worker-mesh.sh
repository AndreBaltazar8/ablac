#!/usr/bin/env bash
# Run the Panda Wilds worker-message probe (20 chunks as a smoke test, 256 for timing).
set -euo pipefail

compiler=${1:-build/ablac}
chunks=${2:-20}
[[ $chunks =~ ^[1-9][0-9]*$ ]] || { echo "expected a positive chunk count" >&2; exit 2; }
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$project_root"

cases=tests/cases/wasm-worker-mesh
output=build/wasm-worker-mesh
mkdir -p "$output"
"$compiler" build "$cases/build.ab" -o "$output/build-driver"
"$output/build-driver"
"$compiler" build "$cases/serial.ab" -o "$output/serial"
"$output/serial" "$chunks" > "$output/serial.mjs"
cp "$cases/scenario.mjs" "$output/"

node tools/wasm-threads/node.mjs "$output/scenario.mjs"
for name in google-chrome google-chrome-stable chromium chromium-browser; do
    if chrome=$(command -v "$name"); then
        node tools/wasm-threads/browser.mjs "$chrome" "$output" scenario.mjs --no-isolation
        exit
    fi
done
echo "wasm worker mesh: Chrome smoke skipped: no Chrome or Chromium found on PATH"

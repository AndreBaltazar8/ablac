#!/usr/bin/env bash
# Build the harness fixture with Abla, then run one portable Worker scenario
# under Node and under an installed Chrome when available.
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
for name in google-chrome google-chrome-stable chromium chromium-browser; do
    if chrome=$(command -v "$name"); then
        node tools/wasm-threads/browser.mjs "$chrome" "$output_directory" scenario.mjs
        exit
    fi
done
echo "wasm threads: Chrome smoke skipped (no installed Chrome or Chromium found)"

#!/usr/bin/env bash
# Build the harness and worker-mode fixtures with Abla, then run them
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
cases=tests/cases/wasm-worker-loader
worker_output=build/wasm-worker-loader
mkdir -p "$worker_output"
rm -f "$worker_output"/{abla-worker.wasm,abla-worker.mjs,abla-worker-entry.mjs,stateful.wasm}
"$compiler" build "$cases/build.ab" -o "$worker_output/build-driver"
"$worker_output/build-driver"
"$compiler" build "$cases/build-stateful.ab" -o "$worker_output/stateful-driver"
"$worker_output/stateful-driver"
"$compiler" build "$cases/stateful.ab" -o "$worker_output/stateful"
"$worker_output/stateful"
cp "$cases/scenario.mjs" "$worker_output/"
node tools/wasm-threads/node.mjs "$worker_output/scenario.mjs"

cases=tests/cases/wasm-worker-lifecycle
rm -f "$worker_output/lifecycle.wasm"
"$compiler" build "$cases/build.ab" -o "$worker_output/lifecycle-driver"
"$worker_output/lifecycle-driver"
cp "$cases/"*.mjs "$worker_output/"
node tools/wasm-threads/node.mjs "$worker_output/scenario-lifecycle.mjs"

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

for name in google-chrome google-chrome-stable chromium chromium-browser; do
    if chrome=$(command -v "$name"); then
        node tools/wasm-threads/browser.mjs "$chrome" "$output_directory" scenario.mjs
        node tools/wasm-threads/browser.mjs "$chrome" "$worker_output" scenario.mjs --no-isolation
        node tools/wasm-threads/browser.mjs "$chrome" "$worker_output" scenario-lifecycle.mjs --no-isolation
        node tools/wasm-threads/browser.mjs "$chrome" "$codec_output" scenario.mjs --no-isolation
        exit
    fi
done
echo "wasm threads: Chrome smoke skipped: no Chrome or Chromium found on PATH"

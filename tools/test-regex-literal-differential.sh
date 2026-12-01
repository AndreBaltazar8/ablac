#!/usr/bin/env bash
# $regex literals (checked and compiled at build time, with their typed named captures) against run-time regexCompile on the random patterns of tools/regex-node/gen.mjs:
# tools/regex-node/literal.mjs builds generated programs in ABLA_COMPILE_EVAL interp, jit and auto, comparing literal, compiled Regex, typed fields, numbered groups and the
# same lines computed at compile time (#); the refused patterns must be refused at their literals with the same offset and message. A difference is a FINDING and fails the run.
# About 6 minutes for 1000 patterns; not part of the suite. Usage: tools/test-regex-literal-differential.sh [compiler] [patterns] [seed]
set -euo pipefail
compiler=${1:-build/ablac}
patterns=${2:-1000}
seed=${3:-1}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
command -v node > /dev/null || { echo "regex-literal: no node; skipped"; exit 0; }
mkdir -p build
out=$(mktemp -d "$root/build/regex-literal.XXXXXXXX")
trap 'rm -rf "$out"' EXIT
"$compiler" build tools/regex-node/run.ab -o "$out/run" --no-cache > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
REGEX_NODE_TMP=$out timeout 1500 node tools/regex-node/literal.mjs "$compiler" "$out/run" "$patterns" "$seed" 150

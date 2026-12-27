#!/usr/bin/env bash
# abla/regex against JavaScript's RegExp (V8, u and d flags): tools/regex-node/differential.mjs makes random patterns (a third of them damaged) and texts, compares compile
# verdicts, find with its groups, findAll, the whole-text match and replace in byte offsets, and times the patterns that make a backtracking engine exponential
# ((a+)+$, (a|aa)*b, (x+x+)+y, nested counted repeats and the like) with ours bounded at 2 s each. Cases the two languages differ on by design (a group under a repetition,
# a repetition of a body that can be empty, findAll after an empty match, V8 matching inside a surrogate pair) are left out of the comparison and counted. A difference elsewhere, a
# pattern ours takes that JavaScript refuses in both its modes, or a search over its bound is a FINDING and fails the run. Skipped, with a message, without node.
# Usage: tools/test-regex-node-differential.sh [compiler] [patterns] [seed]
set -euo pipefail
compiler=${1:-build/ablac}
patterns=${2:-4000}
seed=${3:-1}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
command -v node > /dev/null || { echo "regex-node: no node; skipped"; exit 0; }
mkdir -p build
out=$(mktemp -d "$root/build/regex-node.XXXXXXXX")
trap 'rm -rf "$out"' EXIT
"$compiler" build tools/regex-node/run.ab -o "$out/run" --no-cache > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
REGEX_NODE_TMP=$out timeout 900 node tools/regex-node/differential.mjs "$out/run" "$patterns" "$seed"
timeout 90 node tools/regex-node/whole.mjs "$out/run" "$out/whole" "$seed"

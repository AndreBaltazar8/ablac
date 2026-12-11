#!/usr/bin/env bash
# The browser compiler's build product (tools/build-playground.sh, #1138): built twice at once, the same byte for byte, and the unpacked
# package checks out (tools/playground/package-check.mjs: manifest hashes, the sizes under their limits, the stdlib bundle loaded over
# HTTP, a program run with the evaluator).
#
# The merge gate's run compares what the compiler itself makes: the module's LLVM text as its front end wrote it, kept by both builds
# (ABLA_COMPILER_BITCODE), the second stopping there (ABLA_COMPILER_BITCODE_ONLY=1), as the bootstrap check compares stage 2 and
# stage 3. That saves a whole release build (about 250 CPU seconds). The shipped archive's own claim, two whole builds giving the same
# archive, is checked where the release is: a release-mode run (RUN_TESTS_FULL=1: gate-release and the release's static suite) and the
# nightly's static suite (PLAYGROUND_BUILD_TWICE=1, .github/workflows/static-suite.yml) build both archives and compare them.
set -euo pipefail

compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/build/playground-test"
rm -rf "$out"
mkdir -p "$out"
twice=
[[ -n ${RUN_TESTS_FULL:-} || ${PLAYGROUND_BUILD_TWICE:-} == 1 ]] && twice=1

# On the four-CPU EPYC runner, the two builds had received only 605 CPU
# seconds in total when the 900-second wall timer expired. Allow more
# scheduling time when the suite oversubscribes the runner. Keep the
# original CPU ceiling per process and both independent release builds.
source "$root/tools/suite-wall-limit.sh"
extend_suite_wall_limit "playground build" 1200 600

ABLA_COMPILER_BITCODE="$out/one.ll" "$root/tools/build-playground.sh" "$compiler" "$out/one" > "$out/one.path" 2> "$out/one.log" &
first=$!
if [[ -n $twice ]]; then
    "$root/tools/build-playground.sh" "$compiler" "$out/two" > "$out/two.path" 2> "$out/two.log" &
else
    ABLA_COMPILER_BITCODE="$out/two.ll" ABLA_COMPILER_BITCODE_ONLY=1 \
        "$root/tools/build-playground.sh" "$compiler" "$out/two" > "$out/two.path" 2> "$out/two.log" &
fi
second=$!
status=0
wait "$first" || status=1
wait "$second" || status=1
if ((status)); then
    tail -n 20 "$out/one.log" "$out/two.log" >&2
    echo "playground build: a build failed" >&2
    exit 1
fi
[[ -s $out/one.ll ]] || { echo "playground build: the whole build kept no module text" >&2; exit 1; }
if [[ -n $twice ]]; then
    cmp "$(cat "$out/one.path")" "$(cat "$out/two.path")" || { echo "playground build: two builds differ" >&2; exit 1; }
else
    [[ ! -e $out/two/stage/browser-compiler.wasm ]] || { echo "playground build: the build that stops at the module text built the module" >&2; exit 1; }
    cmp "$out/one.ll" "$(cat "$out/two.path")" || { echo "playground build: two builds' front ends wrote different module text" >&2; exit 1; }
fi
mkdir -p "$out/unpacked"
tar -xzf "$(cat "$out/one.path")" -C "$out/unpacked"
node --liftoff-only --stack-size=492 "$root/tools/playground/frontend-check.mjs" --cold-hello \
    "$out/one/stage/browser-compiler.wasm" "$root"
node "$root/tools/playground/package-check.mjs" "$out/unpacked"/abla-playground-*
if [[ -n $twice ]]; then
    echo "playground build: two builds gave the same archive, $(stat -c %s "$(cat "$out/one.path")") bytes"
else
    echo "playground build: two builds' front ends wrote the same module text ($(stat -c %s "$out/one.ll") bytes); the archive, $(stat -c %s "$(cat "$out/one.path")") bytes, checks out"
fi

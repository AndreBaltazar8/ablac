#!/usr/bin/env bash
set -euo pipefail
# The editor service answers a request that outruns ABLA_ANALYSIS_BUDGET_MS (60 s by default) with an incomplete result. These analyse the compiler's own source and run
# beside other tests, so they give it the longest budget: a loaded run would otherwise compare an incomplete answer with a complete one (#1206).
export ABLA_ANALYSIS_BUDGET_MS=${ABLA_ANALYSIS_BUDGET_MS:-600000}
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
compiler=${1:-build/ablac}
# `tools/test-analysis-graph.sh COMPILER i/n` runs the i-th of n parts of the tests (tests/analysis-graph/session.mjs): the suite
# lists four, which take about the same time by tests/analysis-graph/case-times.tsv, and every test is in exactly one.
if [[ -n ${2:-} ]]; then export ANALYSIS_TEST_SHARD=$2; fi
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
cd "$root"
ABLA_SYSROOT="$root" ABLA_COMPILE_EVAL=jit node tests/analysis-graph/session.mjs "$compiler"
# Edits that change no token, with the first part.
if [[ ${ANALYSIS_TEST_SHARD:-1/1} == 1/* && -z ${ANALYSIS_TEST_FILTER:-} ]]; then
    quiet=$(mktemp -d /tmp/analysis-quiet.XXXXXX)
    trap 'rm -rf "$quiet"' EXIT
    ABLA_SYSROOT="$root" ABLA_COMPILE_EVAL=jit node tests/analysis-graph/quiet.mjs "$compiler" "$quiet/work"
fi

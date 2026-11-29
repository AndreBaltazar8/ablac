#!/usr/bin/env bash
# The Abla port of the differential fuzzer (tools/fuzz), kept short for the suite: the PRNG's reference vectors and
# the comparison self-test, a planted disagreement that the minimiser must find and reduce, a check's own oracle
# failure and a shared non-zero exit through the real six-way runner, two fixed seeds, the recorded cases, and a
# wrong expectation that each oracle (drop logs, gzip, JSON, YAML) must report in every mode, and one seed of each
# campaign (hosted tasks, panics, hostless capabilities, shared globals, compile-time tiers, strict-versus-flat imports, integer stores,
# module and subparser graphs with their cache
# phases, cross-target tiers, subparser refusals, runtime seals, formatter, region poison), and the regex campaign: abla/regex against the independent oracle on
# two fixed seeds, the oracle against the recorded Python results, and a planted oracle fault; and the editor's checked scalar bodies
# against full typing (tools/fuzz/analysis-scalar.mjs). Long
# campaigns run outside the suite (tools/fuzz/run --seeds ...).
# Its steps are in tools/fuzz/suite.sh, which runs each through quiet-step.sh, in the work folders of work-folders.sh.
set -euo pipefail

compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
cd "$(dirname "${BASH_SOURCE[0]}")/.."
exec tools/fuzz/work-folders.sh tools/fuzz/suite.sh "$compiler"

#!/usr/bin/env bash
# The fuzz suite (tools/test-fuzz-abla.sh runs it): the scripts' own tests, then each step of suite-steps.sh with its seeds.
#   tools/fuzz/suite.sh COMPILER
set -euo pipefail
compiler=$1
cd "$(dirname -- "${BASH_SOURCE[0]}")/../.."
tools/fuzz/test-quiet-step.sh
tools/fuzz/quiet-upload-check.sh
step() { tools/fuzz/quiet-step.sh "$1" "$2" tools/fuzz/suite-steps.sh "$1" "$compiler"; }

step selftest -
step control-minimise -
step control-oracle-status -
step build-paths -
step record 100000-100001
step replay -
step control-oracle -
step hosted-tasks 100000
step panics 100008
step targets 100008-100016
step hostless-capabilities -
step shared-globals 100000
step module-graphs 100002
step compile-time-tiers 100000
step compile-widths 102000-102001
step strict-flat 100000-100001
step integer-stores 100000-100005
step subparser-graphs 100001
step cross-target-tiers 100001
step subparser-refusals -
step runtime-seals-keep 100000
step runtime-seals 100000
step formatter 100000
step drop-differential 100000
step region-poison 100000
step region-output -
step regex 100000-100001
step control-regex -
step regex-corpus -
step analysis-control -
if [[ -n ${RUN_TESTS_FULL:-} ]]; then step analysis-seeds 1-3; fi

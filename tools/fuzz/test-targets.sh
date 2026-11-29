#!/usr/bin/env bash
# The real target arms of the fuzzer and the WASI-specific panic verdict (target-steps.sh, through quiet-step.sh).
set -euo pipefail
compiler=$1
exec tools/fuzz/quiet-step.sh targets 100008-100016 tools/fuzz/target-steps.sh "$compiler"

#!/usr/bin/env bash
# A differential fuzzer for the region checker (tools/region-fuzz/fuzz.mjs): random programs that make values in a `region { }` and send them through
# calls, constructors, arrays, lambdas, locals and named arguments to module values that outlive it, or to objects that die with it. A program the
# compiler builds is run with the region and with a plain block (nothing freed), after a churn, with and without ABLA_GC_STRESS: a crash or another
# output means the checker accepted something unsound. This is the short run for the suite (a fixed seed, 80 programs); holes already reported are in
# tools/region-fuzz/known-holes.txt and do not fail it. Needs node, like the differential tests.
# Usage: tools/test-region-fuzz.sh [compiler]
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
command -v node > /dev/null || { echo 'region fuzz: skipped (no node)'; exit 0; }
output_directory="$root/build/region-fuzz"
rm -rf "$output_directory"
mkdir -p "$output_directory"
export ABLA_SYSROOT=$root FUZZ_KNOWN="$root/tools/region-fuzz/known-holes.txt"
status=0
node tools/region-fuzz/fuzz.mjs "$compiler" 7 80 "$output_directory" 60 > "$output_directory/run.log" 2>&1 || status=$?
if ((status != 0)); then
    echo "region fuzz: the checker accepted a program that is unsound:" >&2
    cat "$output_directory/run.log" >&2
    exit 1
fi
summary=$(cat "$output_directory/summary.json")
built=$(sed -n 's/.*"built":\([0-9]*\).*/\1/p' <<< "$summary")
refused=$(sed -n 's/.*"refused":\([0-9]*\).*/\1/p' <<< "$summary")
((built >= 1 && refused >= 1)) || { echo "region fuzz: the programs were not a mix of built and refused: $summary" >&2; exit 1; }
echo "region fuzz: $summary (built programs run with the region and without, with and without ABLA_GC_STRESS)"

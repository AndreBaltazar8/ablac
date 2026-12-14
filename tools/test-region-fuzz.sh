#!/usr/bin/env bash
# A differential fuzzer for the region checker (tools/region-fuzz/fuzz.mjs): random programs that make values in a `region { }` and send them through
# calls, constructors, arrays, lambdas, locals and named arguments to module values that outlive it, or to objects that die with it. A program the
# compiler builds is run with the region and with a plain block (nothing freed), after a churn, with and without ABLA_GC_STRESS: a crash or another
# output means the checker accepted something unsound. This is the short run for the suite (80 mixed programs, 8 captures and 32 paired cases); holes already reported are in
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
    echo "region fuzz: the run failed:" >&2
    cat "$output_directory/run.log" >&2
    exit 1
fi
summary=$(cat "$output_directory/summary.json")
built=$(sed -n 's/.*"built":\([0-9]*\).*/\1/p' <<< "$summary")
refused=$(sed -n 's/.*"refused":\([0-9]*\).*/\1/p' <<< "$summary")
((built >= 1 && refused >= 1)) || { echo "region fuzz: the programs were not a mix of built and refused: $summary" >&2; exit 1; }
echo "region fuzz: $summary (built programs run with the region and without, with and without ABLA_GC_STRESS)"

# A successful front end followed by either failed link must fail the run,
# even if the other variant built. No generated program should run here.
for variant in r p; do
    probe="$output_directory/fail-$variant"
    cat >"$probe" <<EOF_STUB
#!/usr/bin/env bash
if [[ \$1 == build && \$2 == */prog-$variant.ab ]]; then
    echo 'simulated link failure' >&2
    exit 1
fi
exit 0
EOF_STUB
    chmod +x "$probe"
    if node tools/region-fuzz/fuzz.mjs "$probe" 7 1 "$probe.out" 60 >"$probe.log" 2>&1 ||
        ! grep -q 'simulated link failure' "$probe.log" ||
        ! grep -q '"built":0,.*"buildFailures":1' "$probe.out/summary.json"; then
        echo "region fuzz: missed a failed link ($variant)" >&2
        cat "$probe.log" >&2
        exit 1
    fi
done

# Keep the original stream reproducible. Here we know every chain either reads the
# capture or stores the argument there, so invalid programs cannot count as coverage.
FUZZ_CAPTURES=1 node tools/region-fuzz/fuzz.mjs "$compiler" 7 8 "$output_directory/captures" 60
node -e 'const s = JSON.parse(require("fs").readFileSync(process.argv[1])); if (s.built !== 2 || s.refused !== 6 || s.refusedSafe || s.invalid) process.exit(1)' "$output_directory/captures/summary.json"

# A compiler that always refuses for the expected reason must still fail on the reads.
probe="$output_directory/refuse-reads"
cat >"$probe" <<'EOF_STUB'
#!/usr/bin/env bash
echo 'error[E_SEMANTIC]: function.argument:invoke@42:noescape:function:(Item)->i64:function:(Item)->i64' >&2
exit 1
EOF_STUB
chmod +x "$probe"
if FUZZ_PAIRS=1 node tools/region-fuzz/fuzz.mjs "$probe" 37 1 "$probe.out" 60 >"$probe.log" 2>&1 ||
    ! grep -q 'safe read refused seed 37 index 0 .*transformed,read' "$probe.log" ||
    ! grep -q 'FUZZ_PAIRS=1 FUZZ_FIRST=0 .* 37 1 ' "$probe.log"; then
    echo "region fuzz: missed a planted over-refusal or its replay" >&2
    cat "$probe.log" >&2
    exit 1
fi

# Each index checks a direct and transformed access for both a read and a store.
for seed in 37 91; do
    pairs="$output_directory/pairs-$seed"
    FUZZ_PAIRS=1 node tools/region-fuzz/fuzz.mjs "$compiler" "$seed" 16 "$pairs" 60
    node -e 'const s = JSON.parse(require("fs").readFileSync(process.argv[1])); if (s.built !== 32 || s.refused !== 32 || s.refusedSafe || s.invalid) process.exit(1)' "$pairs/summary.json"
done

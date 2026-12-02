#!/usr/bin/env bash
# Compile-time code run natively (ABLA_COMPILE_EVAL=jit, and auto, which takes a site natively when it can) that starts threads which
# call the compiler through the bridge (CT-THREADS): eight threads a round, a hundred rounds, each reading an environment variable (a
# provider call) at the same time. Before, every bridge call shared one frame stack and one staging area, so a call of one thread emptied
# the result of another's and the build stopped with a panic of the compiler (index 0 out of bounds). Now the calls are serialized, each
# thread has its own staged arguments and results, and the provider's effect check reads the evaluator, not a flag of the process.
#   - jit, auto: the build succeeds and the program prints the total of the hundred rounds (the sum of 800 lengths);
#   - interp: the same, in the evaluator (the threads run when they are awaited).
# Usage: tools/test-ct-threads-bridge.sh [compiler]
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/build/ct-threads-bridge"
rm -rf "$out"
mkdir -p "$out/project/src"
fail() { echo "ct-threads-bridge: $1" >&2; exit 1; }
export ABLA_THREAD_PROBE=probe-value-7c1
printf 'name = "ctthreads"\nversion = "0.1.0"\nentry = "src/main.ab"\ncompileCapabilities = ["environment"]\n' > "$out/project/abla.toml"
cat > "$out/project/src/main.ab" <<'SOURCE'
import "abla/io"
import "abla/compiler"
#compilerGrant("environment")

compile fun probe(seed: int): int = compilerEnvironment("ABLA_THREAD_PROBE").size + seed - seed

compile fun rounds(): int {
    var sum = 0
    var round = 0
    while (round < 100) {
        val a = thread { probe(1) }
        val b = thread { probe(2) }
        val c = thread { probe(3) }
        val d = thread { probe(4) }
        val e = thread { probe(5) }
        val f = thread { probe(6) }
        val g = thread { probe(7) }
        val h = thread { probe(8) }
        sum = sum + await a + await b + await c + await d + await e + await f + await g + await h
        round = round + 1
    }
    sum
}

val total = #rounds()

fun main { println("total $total") }
SOURCE
for mode in interp jit auto; do
    rm -rf "$out/project/build"
    status=0
    ABLA_COMPILE_EVAL=$mode "$compiler" build --project "$out/project" --fast --no-cache > "$out/$mode.log" 2>&1 || status=$?
    [[ $status == 0 ]] || fail "$mode: the build failed ($status): $(grep -m3 'error\|panic' "$out/$mode.log")"
    [[ $("$out/project/build/ctthreads") == "total 12000" ]] || fail "$mode: the program printed $("$out/project/build/ctthreads"), not 'total 12000'"
done
echo "ct threads bridge: threads of a native site call the compiler together, in the evaluator and in both native tiers, and the totals are right"

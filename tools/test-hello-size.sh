#!/usr/bin/env bash
# The code a hello world compiles, counted: the functions and instruction lines of its LLVM code before optimization. Every `ablac run`
# compiles the runtime that its program needs, so runtime code that hello can reach costs each run, and a little more per commit goes
# unnoticed by timings (before 0.2.117 they added up to 4%). Keep code for threads, regions and rare settings where hello doesn't load it, as
# thread-blocks-idle.ab does. If a change needs the room, record the numbers this test prints in the same commit, and say why there.
# Far fewer is a failure too: record it, or the next changes could take it back unseen.
#
#   tools/test-hello-size.sh [compiler]
set -euo pipefail

functions=515
lines=24012

# The runtime differs by platform; one is enough to notice growth.
[[ $(uname -s) == Linux && $(uname -m) == x86_64 ]] || exit 0
# Not resolved: build/ablac is a link to the launcher, which looks for the compiler beside the link.
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
mkdir -p build
scratch=$(mktemp -d "$root/build/hello-size.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export ABLA_CACHE_DIR=$scratch/cache ABLA_DEBUG=0 LC_ALL=C

"$compiler" --emit-llvm tests/cases/tour/01-hello.ab > "$scratch/hello.ll"
now_functions=$(grep -c '^define ' "$scratch/hello.ll" || true)
now_lines=$(grep -c '^  ' "$scratch/hello.ll" || true)

failed=0
# check NAME NOW RECORDED: within 1% of the recorded number, either way.
check() {
    if (($2 * 100 > $3 * 101)); then
        echo "hello size: hello compiles $2 $1, more than the recorded $3 and 1% room" >&2
        failed=1
    elif (($2 * 100 < $3 * 99)); then
        echo "hello size: hello compiles only $2 $1, recorded are $3" >&2
        failed=1
    fi
}
check functions "$now_functions" "$functions"
check lines "$now_lines" "$lines"
if ((failed)); then
    echo "hello size: to record this, set functions=$now_functions and lines=$now_lines in tools/test-hello-size.sh" >&2
    exit 1
fi
echo "hello size: $now_functions functions and $now_lines lines of LLVM code, as recorded"

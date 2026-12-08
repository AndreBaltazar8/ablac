#!/usr/bin/env bash
# Which Binaryen `wasm-opt` this host resolves, and whether it is new enough for the Wasm output the compiler optimizes with it.
#
#   tools/check-wasm-opt-version.sh [--report] [WASM-OPT]
#
# WASM-OPT defaults to the one on PATH (the one the compiler runs: src/toolchain.ab's release Wasm step). The minimum is the number in
# tools/wasm-opt-min-version (the version of the repo's nix pin, the only one the threaded Wasm target is tested with). Prints one line,
# `wasm-opt: <path> version <N> (minimum <M>)`. Exit 0 when N >= M, 1 when below, 2 when there is none or its version does not parse.
# With --report the line is printed and the exit is always 0: for hosts whose Binaryen comes from a package manager and is not yet
# known to meet the minimum (the dynamic Linux package's apt, Homebrew), so a job learns what it resolves without failing on it.
set -euo pipefail

report=0
if [[ ${1:-} == --report ]]; then report=1; shift; fi
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
minimum=$(tr -d ' \t\r\n' < "$root/tools/wasm-opt-min-version")
[[ $minimum =~ ^[0-9]+$ ]] || { echo "wasm-opt version: tools/wasm-opt-min-version is not a number: $minimum" >&2; exit 2; }
tool=${1:-wasm-opt}
resolved=$(command -v -- "$tool" || true)
if [[ -z $resolved ]]; then
    echo "wasm-opt: none found ($tool) (minimum $minimum)"
    if ((report)); then exit 0; fi
    exit 2
fi
output=$("$resolved" --version 2>&1 || true)
# `wasm-opt version 132 (version_132)`; older releases print `wasm-opt version_105`.
if [[ $output =~ version[\ _]([0-9]+) ]]; then
    found=${BASH_REMATCH[1]}
else
    echo "wasm-opt: $resolved prints no version: $output (minimum $minimum)"
    if ((report)); then exit 0; fi
    exit 2
fi
echo "wasm-opt: $resolved version $found (minimum $minimum)"
if ((found < minimum)) && ((!report)); then exit 1; fi
exit 0

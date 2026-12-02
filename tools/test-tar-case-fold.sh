#!/usr/bin/env bash
# tarCaseFoldCollision (tests/cases/tar-case-fold): names a case-folding file system reads as one, from both readers' entries; fast and release builds.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/build/tar-case-fold"
mkdir -p "$out"
cd "$root"
for mode in --fast ""; do
    # shellcheck disable=SC2086
    "$compiler" build tests/cases/tar-case-fold/main.ab -o "$out/program" $mode --no-cache \
        >"$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
    for stress in 0 1; do
        status=0
        ABLA_GC_STRESS=$stress "$root/tools/run-limited.sh" "$out/program" || status=$?
        [[ $status -eq 42 ]] || { echo "tar case fold: status $status (mode '$mode', stress $stress)" >&2; exit 1; }
    done
done
echo "tar-case-fold: names that differ only in case are found from both readers' entries; directories that do merge, other names apart"

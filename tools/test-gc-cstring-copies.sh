#!/usr/bin/env bash
# The C-string copy a system call or a C call reads stays alive until the call returns, also when another thread collects while the call
# waits, or the C function calls back into code that collects (tests/cases/gc-cstring-copies). Plain and with ABLA_GC_POISON=1 (a collection
# overwrites what it frees), in a release and a --fast build.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
[[ $(uname -s) == Linux ]] || { echo 'gc cstring copies: Linux only'; exit 0; }
out="$root/build/gc-cstring-copies"
rm -rf "$out"
mkdir -p "$out"
for mode in release fast; do
    flags=(--no-cache)
    [[ $mode == fast ]] && flags+=(--fast)
    "$compiler" build tests/cases/gc-cstring-copies/main.ab -o "$out/copies-$mode" "${flags[@]}" > "$out/build-$mode.log" 2>&1 \
        || { cat "$out/build-$mode.log" >&2; echo "gc cstring copies: ($mode) did not build" >&2; exit 1; }
    for variant in "ABLA_GC_X=0" "ABLA_GC_POISON=1"; do
        status=0
        result=$(env $variant timeout 300 "$out/copies-$mode" 2>&1) || status=$?
        [[ $status -eq 0 && $result == "gc cstring copies ok" ]] ||
            { echo "gc cstring copies ($mode, $variant): status $status: $(echo "$result" | head -3)" >&2; exit 1; }
    done
done
echo "gc cstring copies ok"

#!/usr/bin/env bash
# A worker created before a signal watch cannot take TERM away from main.
set -euo pipefail
compiler=${1:-build/ablac}
mkdir -p build/worker-signals
for mode in default fast; do
    set --
    if [[ $mode == fast ]]; then set -- --fast; fi
    program=$PWD/build/worker-signals/$mode
    "$compiler" build tests/cases/worker-signals/main.ab "$@" -o "$program"
    "$program" check
    "$program" exec
    "$program" preblocked
    status=0
    "$program" default || status=$?
    [[ $status == 143 ]] || { echo "main in await: expected TERM, got $status" >&2; exit 1; }
done
echo 'worker signals: main watch, nested exec and default termination ok'

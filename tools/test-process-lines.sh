#!/usr/bin/env bash
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
"$compiler" build tests/cases/process-lines/main.ab --fast -o "$out/check"
if [[ $(uname -s) == Linux ]] && command -v strace >/dev/null && strace -o /dev/null true 2>/dev/null; then
    (cd "$out" && timeout 30 strace -e trace=kill -o signals ./check)
    for pidfile in exited.pid parent.pid; do
        if grep -F "kill($(cat "$out/$pidfile")," "$out/signals"; then
            echo "stop signalled an exited child" >&2
            exit 1
        fi
    done
else
    (cd "$out" && timeout 30 ./check)
fi

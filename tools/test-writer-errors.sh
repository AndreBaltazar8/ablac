#!/usr/bin/env bash
set -euo pipefail
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
"${1:-build/ablac}" build tests/cases/writer-errors/main.ab --fast -o "$out/check"
[[ $("$out/check" ok) == payload ]]
"$out/check" full >/dev/full
# Close the only reader before starting the producer.
mkfifo "$out/pipe"
exec 3<>"$out/pipe" 4>"$out/pipe"
exec 3>&-
env --default-signal=PIPE "$out/check" pipe >&4

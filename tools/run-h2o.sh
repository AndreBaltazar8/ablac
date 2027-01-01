#!/usr/bin/env bash
# Runs h2o without an io_uring (tests/cases/http2/h2o-no-io-uring.c says why), in place of this shell, so that $! is h2o.
# No locked memory is allowed at all: an h2o that makes a ring after all fails here every time, not only on a busy machine.
# Usage: tools/run-h2o.sh DIRECTORY CONFIG     DIRECTORY takes the preloaded library.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
directory=$(cd -- "$1" && pwd)
if grep -q 'io_uring' "$2"; then
    echo "run-h2o: $2 asks for an io_uring, which h2o doesn't get here" >&2
    exit 2
fi
clang -shared -fPIC -O1 -Wall -Werror -Wno-unused-command-line-argument "$root/tests/cases/http2/h2o-no-io-uring.c" -o "$directory/h2o-no-io-uring.so"
ulimit -l 0
LD_PRELOAD="$directory/h2o-no-io-uring.so" exec h2o -c "$2"

#!/usr/bin/env bash
# SocketId (abla/sys/linux/net): a connection detached into an id is read, written, watched and closed without trusted code and adopted
# back into a connection (tests/cases/socket-id, exit 42 and "socket-id ok"), and making an id from a number in an ordinary function is
# native.trust:SocketId.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
[[ $compiler == /* ]] || compiler="$project_root/$compiler"
case_directory="$project_root/tests/cases/socket-id"
output_directory="$project_root/build/socket-id"
rm -rf "$output_directory"
mkdir -p "$output_directory"

"$compiler" build "$case_directory/main.ab" -o "$output_directory/main" --no-cache
set +e
output=$("$project_root/tools/run-limited.sh" "$output_directory/main" 2>&1)
status=$?
set -e
[[ $status == 42 && $output == "socket-id ok" ]] || { echo "socket-id: exited $status, printed: $output" >&2; exit 1; }

set +e
log=$("$compiler" build "$case_directory/untrusted.ab" -o "$output_directory/untrusted" --no-cache 2>&1)
status=$?
set -e
[[ $status != 0 && $log == *"native.trust:SocketId"* ]] ||
    { echo "socket-id: an ordinary function made an id: $log" >&2; exit 1; }

echo "socket-id: a detached socket is used through its id and adopted back; only trusted code makes an id from a number"

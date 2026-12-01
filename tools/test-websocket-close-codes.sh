#!/usr/bin/env bash
# A peer that breaks the WebSocket protocol fails the connection with its RFC 6455 7.4.1 close code (1002, 1007, 1009) on the blocking
# server, abla/websocket/event and abla/websocket/server alike (tests/cases/websocket-close-codes), and a client refuses a masked frame
# from its server.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/build/websocket-close-codes"
rm -rf "$out"
mkdir -p "$out"
source="$root/tests/cases/websocket-close-codes/main.ab"
expected=$(sed -n '/^\/\/ output:$/,$p' "$source" | sed '1d; s|^// ||')
"$compiler" build "$source" -o "$out/program" --fast > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
result=$(timeout 120 "$out/program" 2>&1) || result="failed: $result"
[[ $result == "$expected" ]] || { echo "websocket-close-codes: got" >&2; echo "$result" >&2; echo "expected" >&2; echo "$expected" >&2; exit 1; }
echo 'websocket close codes: 1002, 1007 and 1009 on all three servers; a client refuses a masked server frame'

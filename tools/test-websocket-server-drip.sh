#!/usr/bin/env bash
# A WebSocket frame sent a few bytes at a time costs the WebSocket server (abla/websocket/server) time in proportion to its size, not its
# square (#1139 area 4; tests/cases/websocket-server/drip.ab), and it reads plain HTTP requests as the HTTP servers do: request line,
# framing fields, absolute form (framing.ab, with the event server's upgrade line). A request head sent a byte at a time does not outlast the
# handshake timeout (slow-head.ab), and the event server closes silent clients (event-timeouts.ab).
# A message in very many fragments costs both servers work and memory in proportion to it (tests/cases/websocket-fragments).
# The event server and the blocking connection join a large frame that drips in once, not again for every read (drip.ab there).
# Usage: tools/test-websocket-server-drip.sh [compiler]
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/websocket-server-drip
rm -rf "$out"
mkdir -p "$out"
"$compiler" build tests/cases/websocket-server/drip.ab -o "$out/drip" --no-cache
result=$("$root/tools/run-limited.sh" "$out/drip") || { echo "websocket-server-drip: $result" >&2; exit 1; }
[[ $result == 'websocket-server drip ok' ]] || { echo "websocket-server-drip: $result" >&2; exit 1; }
echo "$result"
"$compiler" build tests/cases/websocket-server/framing.ab -o "$out/framing" --no-cache
result=$("$root/tools/run-limited.sh" "$out/framing") || { echo "websocket-server-drip: framing: $result" >&2; exit 1; }
[[ $result == 'websocket-server framing ok' ]] || { echo "websocket-server-drip: framing: $result" >&2; exit 1; }
echo "$result"
"$compiler" build tests/cases/websocket-server/slow-head.ab -o "$out/slow-head" --no-cache
result=$("$root/tools/run-limited.sh" "$out/slow-head") || { echo "websocket-server-drip: slow-head: $result" >&2; exit 1; }
[[ $result == 'websocket-server slow head ok' ]] || { echo "websocket-server-drip: slow-head: $result" >&2; exit 1; }
echo "$result"
"$compiler" build tests/cases/websocket-server/event-timeouts.ab -o "$out/event-timeouts" --no-cache
result=$("$root/tools/run-limited.sh" "$out/event-timeouts") || { echo "websocket-server-drip: event-timeouts: $result" >&2; exit 1; }
[[ $result == 'websocket event timeouts ok' ]] || { echo "websocket-server-drip: event-timeouts: $result" >&2; exit 1; }
echo "$result"
"$compiler" build tests/cases/websocket-fragments/main.ab -o "$out/fragments" --no-cache
result=$("$root/tools/run-limited.sh" "$out/fragments") || { echo "websocket-server-drip: fragments: $result" >&2; exit 1; }
[[ $result == 'websocket fragments ok' ]] || { echo "websocket-server-drip: fragments: $result" >&2; exit 1; }
echo "$result"
"$compiler" build tests/cases/websocket-fragments/drip.ab -o "$out/frame-drip" --no-cache
result=$("$root/tools/run-limited.sh" "$out/frame-drip") || { echo "websocket-server-drip: frame-drip: $result" >&2; exit 1; }
[[ $result == 'websocket drip ok' ]] || { echo "websocket-server-drip: frame-drip: $result" >&2; exit 1; }
echo "$result"

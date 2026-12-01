#!/usr/bin/env bash
# abla/http/h2's server against node:http2 on the same raw frames (tools/http2-node/differential.mjs): SETTINGS and frame validation, stream ids and states, padding, PRIORITY,
# GOAWAY, flow-control windows, CONTINUATION (empty, huge and endless blocks), HPACK (table size updates, Huffman padding, integer overflow, malformed fields and requests),
# and floods (Rapid Reset, PING, SETTINGS, empty DATA, unfinished streams), each over h2c with prior knowledge to both servers, one connection per case. A case node refuses
# (an RST_STREAM or GOAWAY with an error, or a closed connection) and ours does not is a FINDING and fails the run; ours refusing what node takes is counted as stricter. A
# server that no longer answers a request after a case is DEAD. The resident memory of each server around every flood is printed.
# Skipped, with a message, without node. Usage: tools/test-http2-node-differential.sh [compiler]
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
command -v node > /dev/null || { echo "http2-node: no node; skipped"; exit 0; }
mkdir -p build
out=$(mktemp -d "$root/build/http2-node.XXXXXXXX")
trap 'rm -rf "$out"' EXIT
"$compiler" build tools/h2spec/server.ab -o "$out/server" --no-cache > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
status=0
timeout 900 node tools/http2-node/differential.mjs "$out/server" 0 h2only > "$out/result.txt" 2>&1 || status=$?
grep -E '^(FINDING|DEAD|stricter) |^http2-node:' "$out/result.txt" || true
((status == 0)) || { echo "http2-node: failed (status $status); the full result:" >&2; cat "$out/result.txt" >&2; exit 1; }

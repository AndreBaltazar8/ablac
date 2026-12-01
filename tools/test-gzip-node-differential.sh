#!/usr/bin/env bash
# abla/compression/gzip against zlib (through node:zlib): tools/gzip-node/differential.mjs makes about 3200 gzip files (zlib's output at every level, strategy, window size and memory level;
# damaged copies of small ones: every bit flipped, every truncation, bytes appended, other members, header fields and flags, wrong CRCs and lengths; deflate streams written by hand
# that break each rule of RFC 1951; output limits below, at and above the true size), runs the decoder of tools/gzip-node/diff.ab on them whole and streamed at 1, 7 and 4096 bytes of input
# at a time, reads our encoder's output with zlib, and reads a 512 MiB decompression bomb with the memory measured. A file ours takes and zlib refuses, other data, a limit not held, a
# difference between the streaming and the whole-buffer reader, or output zlib refuses is a FINDING and fails the run. Ours refusing what zlib takes counts as stricter (ours takes exactly
# one member and nothing after it). Skipped, with a message, without node. Usage: tools/test-gzip-node-differential.sh [compiler]
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
command -v node > /dev/null || { echo "gzip-node: no node; skipped"; exit 0; }
mkdir -p build
out=$(mktemp -d "$root/build/gzip-node.XXXXXXXX")
trap 'rm -rf "$out"' EXIT
"$compiler" build tools/gzip-node/diff.ab -o "$out/diff" --no-cache > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
GZIP_NODE_TMP=$out timeout 900 node tools/gzip-node/differential.mjs "$out/diff"

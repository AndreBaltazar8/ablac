#!/usr/bin/env bash
# The blocking server's request reader (tests/cases/http-blocking-read): a head past the limit, and a head or body cut off by the stream, is refused, HTTP/1.0 with
# Transfer-Encoding is refused, a request ends where its framing says (no pipelined bytes in its body), a tab may come before "chunked", and a
# client reads a chunked response with trailers past 16 KiB.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/build/http-blocking-read"
rm -rf "$out"
mkdir -p "$out"
source="$root/tests/cases/http-blocking-read/main.ab"
expected=$(sed -n '/^\/\/ output:$/,$p' "$source" | sed '1d; s|^// ||')
"$compiler" build "$source" -o "$out/program" --fast > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
result=$(timeout 60 "$out/program" 2>&1) || result="failed: $result"
[[ $result == "$expected" ]] || { echo "http-blocking-read: got" >&2; echo "$result" >&2; echo "expected" >&2; echo "$expected" >&2; exit 1; }
echo 'http blocking read: heads past the limit or cut off refused, HTTP/1.0 chunked refused, no pipelined bytes in a body, client trailers past 16 KiB read'

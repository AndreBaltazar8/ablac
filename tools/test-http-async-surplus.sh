#!/usr/bin/env bash
# The async HTTP client does not reuse a connection whose peer sent bytes after the end of a response (#1139 area 4;
# tests/cases/http-async/surplus.ab), refuses a chunk size that does not fit in a streamed response (chunk-size.ab),
# and holds of an HTTP/2 response about what its body takes, whatever the frames (h2-held.ab). Usage: tools/test-http-async-surplus.sh [compiler]
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/http-async-surplus
rm -rf "$out"
mkdir -p "$out"
"$compiler" build tests/cases/http-async/surplus.ab -o "$out/surplus" --no-cache &
surplus=$!
"$compiler" build tests/cases/http-async/h2-held.ab -o "$out/h2-held" --no-cache &
held=$!
"$compiler" build tests/cases/http-async/chunk-size.ab -o "$out/chunk-size" --no-cache
wait "$surplus"
wait "$held"
result=$("$root/tools/run-limited.sh" "$out/surplus") || { echo "http-async-surplus: $result" >&2; exit 1; }
[[ $result == 'http-async surplus ok' ]] || { echo "http-async-surplus: $result" >&2; exit 1; }
echo "$result"
result=$("$root/tools/run-limited.sh" "$out/chunk-size") || { echo "http-async-chunk-size: $result" >&2; exit 1; }
[[ $result == 'http-async chunk-size ok' ]] || { echo "http-async-chunk-size: $result" >&2; exit 1; }
echo "$result"
result=$("$root/tools/run-limited.sh" "$out/h2-held") || { echo "http-async-h2-held: $result" >&2; exit 1; }
[[ $result == 'http-async h2-held ok' ]] || { echo "http-async-h2-held: $result" >&2; exit 1; }
echo "$result"

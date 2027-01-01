#!/usr/bin/env bash
# The HTTP, HTTPS and WebSocket event servers while they cannot accept a client (at the connection limit, or out of descriptors) and with
# clients that send requests and take no answers (tests/cases/http-event/overload.ab). Linux, and macOS over kqueue.
# Usage: tools/test-http-event-overload.sh [compiler]
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
case $(uname -s) in Linux|Darwin) ;; *) echo 'http-event-overload: Linux and macOS only'; exit 0 ;; esac
out=build/http-event-overload
rm -rf "$out"
mkdir -p "$out"
"$compiler" build tests/cases/http-event/overload.ab -o "$out/overload" --no-cache
# The program takes every descriptor it may have: few, so that it ends soon.
# macOS drops the client that accept has no descriptor for.
waiting=kept
[[ $(uname -s) != Darwin ]] || waiting=dropped
result=$(ulimit -Sn 256 && "$root/tools/run-limited.sh" "$out/overload" "$waiting") || { echo "http-event-overload: $result" >&2; exit 1; }
[[ $result == 'http-event overload ok' ]] || { echo "http-event-overload: $result" >&2; exit 1; }
echo "$result"

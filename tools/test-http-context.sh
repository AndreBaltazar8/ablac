#!/usr/bin/env bash
# The blocking HTTP server with a context (HttpContextRouter, serveHttpContextOnListener): the program owns the context and the server lends
# it to one request at a time, so state kept across requests needs no global. tests/cases/http-context/server.ab serves on an ephemeral
# loopback port; the clients are bash on /dev/tcp, one connection per request. Checked: a count goes up by one per request across
# connections; a body a POST added is there for a later GET with a route parameter; an unknown index and an unknown path are 404; HEAD
# falls back to the GET route; and a second server process starts from a fresh context.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
mkdir -p "$project_root/build"
t=$(mktemp -d "$project_root/build/http-context.XXXXXX")
export ABLA_SYSROOT=$project_root
server=
cleanup() { [[ -z $server ]] || kill "$server" 2> /dev/null || true; rm -rf -- "$t"; }
trap cleanup EXIT
failures=0
fail() { printf 'http context: %s\n' "$1" >&2; failures=$((failures + 1)); }
"$compiler" build "$project_root/tests/cases/http-context/server.ab" -o "$t/server" --fast --no-cache > "$t/build.log" 2>&1 || { cat "$t/build.log" >&2; fail "the server did not build"; exit 1; }
start() {
    [[ -z $server ]] || { kill "$server" 2> /dev/null || true; wait "$server" 2> /dev/null || true; }
    : > "$t/port"
    "$t/server" > "$t/port" 2> /dev/null & server=$!
    local i
    for i in $(seq 1 600); do [[ -s $t/port ]] && break; sleep 0.1; done
    port=$(head -n 1 "$t/port")
    [[ -n $port ]] || { fail "the server did not start"; exit 1; }
}
# send METHOD PATH [BODY]: the status code and the body of the answer, on one line
send() {
    local answer body=${3:-}
    answer=$(timeout 5 bash -c "exec 3<>/dev/tcp/127.0.0.1/$port; printf '%s %s HTTP/1.1\r\nHost: a\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s' '$1' '$2' ${#body} '$body' >&3; cat <&3" 2> /dev/null || echo TIMEOUT)
    printf '%s %s\n' "$(head -n 1 <<< "$answer" | cut -d ' ' -f 2)" "$(tail -n 1 <<< "$answer" | tr -d '\r')"
}

start
[[ $(send GET /hit) == '200 1' ]] || fail "the first hit did not count 1"
[[ $(send GET /hit) == '200 2' ]] || fail "a second connection did not see the count the first left"
[[ $(send GET /hit) == '200 3' ]] || fail "a third connection did not see the count the second left"
[[ $(send POST /notes first) == '201 1' ]] || fail "the first note was not added"
[[ $(send POST /notes second) == '201 2' ]] || fail "the second note was not added after the first"
[[ $(send GET /notes/1) == '200 second' ]] || fail "a note a POST added was not there for a later GET ($(send GET /notes/1))"
[[ $(send GET /notes/9) == '404 no note' ]] || fail "an unknown note was not 404"
[[ $(send GET /none) == '404 not found' ]] || fail "an unknown path was not 404"
head=$(send HEAD /hit)
[[ ${head%% *} == 200 ]] || fail "HEAD did not fall back to the GET route ($head)"
[[ $(send GET /hit) == '200 5' ]] || fail "the HEAD request did not count as a hit"
start
[[ $(send GET /hit) == '200 1' ]] || fail "a new server did not start from a fresh context"

[[ $failures == 0 ]] || { printf 'http context: %d failure(s)\n' "$failures" >&2; exit 1; }
echo "http context: the server lends its context to one request at a time, and each connection sees what the previous ones changed"

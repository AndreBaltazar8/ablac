#!/usr/bin/env bash
# A request sent a few bytes at a time costs the HTTP event servers time in proportion to its size, not its square (#1139 area 4):
# the plain server (tests/cases/http-event/drip.ab) and the HTTPS server, here without TLS (drip-https.ab); and the request, head and response deadlines
# (deadlines.ab, deadlines-https.ab, late.ab); and the server-wide budget of buffered request bytes, HTTP/1 and HTTP/2 (budget.ab); and the request line of a streaming
# route's head (stream-line.ab) and its chunked body's framing (stream-chunked.ab); and a graceful shutdown (SIGTERM) ending run() (shutdown.ab); and deadline starts and idle passes (clock-starts.ab, pass-cost.ab); and one onAbort for a streaming exchange whose body passes the route's limit, when the client then
# closes or sends the rest (stream-abort.ab); and a paused streaming exchange whose output waits (stuck-output.ab); and a client that ends its
# sending side and still reads (half-close.ab); and the 413 for a body over the limit, which a client still sending it gets too (too-large.ab). Servers that cannot accept a client, or whose clients take no answers: tools/test-http-event-overload.sh.
# Usage: tools/test-http-event-drip.sh [compiler]
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/http-event-drip
rm -rf "$out"
mkdir -p "$out"
# The programs are built as two (all-plain.ab, all-tls.ab), each with the server library once; HTTP_EVENT_CASE names the one a process runs.
for group in plain tls; do
    "$compiler" build "tests/cases/http-event/all-$group.ab" -o "$out/all-$group" --no-cache
done
for case in "ready:http-event ready ok" "any-timeout:http-event any timeout ok" "handler-router:http-event handler router ok" "replies:http-event replies ok" "short-receive:http-event short receive ok" "partial:http-event partial ok" "pieces:http-event pieces ok" "retained:http-event retained ok" "drip:http-event drip ok" "drip-https:http-event-tls drip ok" "late:http-event late ok" "deadlines:http-event deadlines ok" "deadlines-https:http-event-tls deadlines ok" "budget:http-event budget ok" "stream-line:http-event stream-line ok" "stream-chunked:http-event stream-chunked ok" "chunk-held:http-event chunk-held ok" "shutdown:http-event shutdown ok" "pass-cost:http-event pass-cost ok" "clock-starts:http-event clock starts ok" "stream-abort:http-event stream-abort ok" "stuck-output:http-event stuck-output ok" "too-large:http-event too large ok" "body-rate:http-event body rate ok" "half-close:http-event half-close ok" "pipeline-depth:http-event pipeline depth ok"; do
    name=${case%%:*} expected=${case#*:}
    program=$out/all-plain
    if grep -q "^import \"./$name.ab\"" tests/cases/http-event/all-tls.ab; then program=$out/all-tls; fi
    # A shutdown that is never seen leaves run() running: 30 s, not the runner's default 600, says so.
    seconds=600
    [[ $name == shutdown ]] && seconds=30
    [[ $name == clock-starts ]] && seconds=90
    result=$(
        # The 1,000 loopback connections have both endpoints in this process.
        args=()
        if [[ $name == clock-starts ]]; then
            hard=$(ulimit -Hn)
            needed=2048
            if [[ $hard != unlimited ]] && (( hard < needed )); then needed=$hard; fi
            if [[ $(ulimit -Sn) != unlimited ]] && (( $(ulimit -Sn) < needed )); then
                ulimit -Sn "$needed" || exit 1
            fi
            count=$(( (needed - 48) / 2 ))
            echo "clock-starts: largest group $count peers" >&2
            (( count >= 100 )) || { echo "clock-starts needs room for at least 100 peers" >&2; exit 1; }
            args=("$count")
        fi
        if [[ $name == retained ]]; then export ABLA_GC_STRESS=1; fi
        # Many pipelined requests do not take a call each.
        if [[ $name == pipeline-depth ]]; then ulimit -Ss 256; fi
        HTTP_EVENT_CASE=$name ABLA_MAX_SECONDS=$seconds "$root/tools/run-limited.sh" "$program" "${args[@]}"
    ) || { echo "http-event-drip: $name: $result" >&2; exit 1; }
    [[ $result == "$expected" ]] || { echo "http-event-drip: $name: $result" >&2; exit 1; }
    echo "$result"
    if [[ $name == half-close ]]; then
        # Exercise pipelining, split reads and half-close over real TLS connections.
        (
            umask 077
            keys=$(mktemp -d "$out/identity.XXXXXX")
            trap 'rm -rf "$keys"' EXIT
            openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
                -keyout "$keys/key" -out "$keys/cert" -subj /CN=localhost \
                -addext subjectAltName=DNS:localhost -days 2
            HTTP_EVENT_CASE=deadlines-https node tests/cases/http-event/pipeline.mjs "$out/all-tls" "$keys/cert" "$keys/key"
            HTTP_EVENT_CASE=pieces node tests/cases/http-event/pieces.mjs "$out/all-tls" "$keys/cert" "$keys/key"
            HTTP_EVENT_CASE=too-large timeout 60 node tests/cases/http-event/too-large.mjs "$out/all-tls" "$keys/cert" "$keys/key"
            HTTP_EVENT_CASE=body-rate timeout 30 node tests/cases/http-event/body-rate.mjs "$out/all-tls" "$keys/cert" "$keys/key"
            HTTP_EVENT_CASE=stream-chunked timeout 60 node tests/cases/http-event/stream-chunked.mjs "$out/all-tls" "$keys/cert" "$keys/key"
            HTTP_EVENT_CASE=half-close timeout 30 node tests/cases/http-event/half-close-tls.mjs "$out/all-tls" "$keys/cert" "$keys/key"
        )
    fi
done

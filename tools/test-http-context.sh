#!/usr/bin/env bash
# Every abla/http server with a context (HttpContextRouter): the blocking server (serveHttpContextOnListener), the event server
# (httpEventServerContext) and the HTTPS event server without TLS (httpsEventServerContext). Each owns the context and lends it to one
# request at a time, so state kept across requests needs no global. tests/cases/http-context/server.ab serves on an ephemeral loopback
# port, the server chosen by its argument; the clients are bash on /dev/tcp, one connection per request. Checked on each: a count goes up
# by one per request across connections; a body a POST added is there for a later GET with a route parameter; an unknown index and an
# unknown path are 404; HEAD falls back to the GET route; and a second server process starts from a fresh context. On the HTTPS server,
# with node, requests over HTTP/2 (h2c, two streams of one connection) see and change the same context as HTTP/1.1 ones.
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
    "$t/server" "$mode" > "$t/port" 2> /dev/null & server=$!
    local i
    for i in $(seq 1 600); do [[ -s $t/port ]] && break; sleep 0.1; done
    port=$(head -n 1 "$t/port")
    [[ -n $port ]] || { fail "the $mode server did not start"; exit 1; }
}
# send METHOD PATH [BODY]: the status code and the body of the answer, on one line
send() {
    local answer body=${3:-}
    answer=$(timeout 5 bash -c "exec 3<>/dev/tcp/127.0.0.1/$port; printf '%s %s HTTP/1.1\r\nHost: a\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s' '$1' '$2' ${#body} '$body' >&3; cat <&3" 2> /dev/null || echo TIMEOUT)
    printf '%s %s\n' "$(head -n 1 <<< "$answer" | cut -d ' ' -f 2)" "$(tail -n 1 <<< "$answer" | tr -d '\r')"
}

for mode in blocking event https; do
    start
    [[ $(send GET /hit) == '200 1' ]] || fail "$mode: the first hit did not count 1"
    [[ $(send GET /hit) == '200 2' ]] || fail "$mode: a second connection did not see the count the first left"
    [[ $(send GET /hit) == '200 3' ]] || fail "$mode: a third connection did not see the count the second left"
    [[ $(send POST /notes first) == '201 1' ]] || fail "$mode: the first note was not added"
    [[ $(send POST /notes second) == '201 2' ]] || fail "$mode: the second note was not added after the first"
    [[ $(send GET /notes/1) == '200 second' ]] || fail "$mode: a note a POST added was not there for a later GET ($(send GET /notes/1))"
    [[ $(send GET /notes/9) == '404 no note' ]] || fail "$mode: an unknown note was not 404"
    [[ $(send GET /none) == '404 not found' ]] || fail "$mode: an unknown path was not 404"
    head=$(send HEAD /hit)
    [[ ${head%% *} == 200 ]] || fail "$mode: HEAD did not fall back to the GET route ($head)"
    [[ $(send GET /hit) == '200 5' ]] || fail "$mode: the HEAD request did not count as a hit"
    start
    [[ $(send GET /hit) == '200 1' ]] || fail "$mode: a new server did not start from a fresh context"

    if [[ $mode == https ]] && command -v node > /dev/null; then
        [[ $(send POST /notes h2-before) == '201 1' ]] || fail "https: a note before the HTTP/2 requests was not added"
        h2=$(timeout 10 node -e '
const http2 = require("node:http2");
const session = http2.connect("http://127.0.0.1:" + process.argv[1]);
const get = (path) => new Promise((done, failed) => {
  const stream = session.request({ ":path": path });
  let status = 0, body = "";
  stream.on("response", (headers) => { status = headers[":status"]; });
  stream.setEncoding("utf8");
  stream.on("data", (chunk) => { body += chunk; });
  stream.on("end", () => done(status + " " + body));
  stream.on("error", failed);
});
(async () => { const first = await get("/hit"); const second = await get("/notes/0"); console.log(first + "|" + second); session.close(); })()
  .catch((error) => { console.log("error " + error.message); session.destroy(); });
' "$port" 2>&1 || echo TIMEOUT)
        [[ $h2 == '200 2|200 h2-before' ]] || fail "https: HTTP/2 requests did not share the context with HTTP/1.1 ones ($h2)"
        [[ $(send GET /hit) == '200 3' ]] || fail "https: an HTTP/1.1 request did not see the hit an HTTP/2 one counted"
    fi
done
[[ $failures == 0 ]] || { printf 'http context: %d failure(s)\n' "$failures" >&2; exit 1; }
echo "http context: the blocking, event and HTTPS servers lend their context to one request at a time (HTTP/1.1 and HTTP/2), and each request sees what the previous ones changed"

# A moved resource stays live through stop, then drops once at drain or scope exit.
owned="$project_root/tests/cases/http-context/owned.ab"
"$compiler" build "$owned" --no-cache -o "$t/owned"
"$t/owned"
sed '/    hit(s)/a\
    c.n += 1
' "$owned" > "$t/reuse.ab"
if "$compiler" --emit-llvm "$t/reuse.ab" > /dev/null 2>"$t/errors"; then
    echo 'http context: server-owned resource reused after move' >&2
    exit 1
fi
grep -F 'ownership.' "$t/errors" >/dev/null || { cat "$t/errors" >&2; exit 1; }

# Applications importing both modules can still name their own types.
cat >"$t/app.ab" <<'ABLA'
class HttpEventOwnedMode(val id: int)
class HttpOwnedDispatcher(val id: int)
ABLA
{
    echo 'import "./app.ab"'
    cat "$owned"
    echo
    echo 'fun ids(mode: HttpEventOwnedMode, dispatcher: HttpOwnedDispatcher): int = mode.id + dispatcher.id'
} >"$t/names.ab"
"$compiler" --emit-llvm "$t/names.ab" >/dev/null

#!/usr/bin/env bash
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

reject() {
    cat >"$tmp/main.ab"
    status=0
    "$compiler" --emit-llvm "$tmp/main.ab" >/dev/null 2>"$tmp/errors" || status=$?
    if [[ $status != 1 || $(grep -c '^error\[' "$tmp/errors") != "$1" ]]; then
        cat "$tmp/errors" >&2
        exit 1
    fi
}
has() { grep -F -- "$1" "$tmp/errors" >/dev/null || { cat "$tmp/errors" >&2; exit 1; }; }
accept() {
    cat >"$tmp/main.ab"
    "$compiler" --emit-llvm "$tmp/main.ab" >/dev/null
}

reject 2 <<'AB'
import "abla/http"
fun read(req: HttpRequest, reply: HttpResponse) {
    req.cookie("sid")
    reply.setCookie("sid", "value")
}
fun main {}
AB
has 'Match the whole cookie name and reject duplicate session cookies.'
has 'Include an `HttpHeader` named `Set-Cookie`'
reject 2 <<'AB'
class HttpRequest()
class HttpResponse()
fun main {
    HttpRequest().cookie("sid")
    HttpResponse().setCookie("sid", "value")
}
AB
if grep -Eq 'duplicate session cookies|Set-Cookie' "$tmp/errors"; then exit 1; fi

reject 1 <<'AB'
import "abla/http"
import "abla/http/form"
fun check(req: HttpRequest): bool = !req.parseQuery().succeeded
fun main {}
AB
has 'member:Result<HttpFields>.succeeded'

reject 1 <<'AB'
import "abla/json"
class Server {}
fun logPort(server: Server): Json = $json {"port": server.missingPort()}
fun main {}
AB
has 'method.unknown:Server.missingPort'

reject 3 <<'AB'
class Server {
    fun log(n: int) {}
    fun log(n: string) {}
}
fun main {
    Server().log(missing)
    val x = !1
    val y = unrelated
}
AB
has 'identifier:missing'
has 'unary.boolean'
has 'identifier:unrelated'

accept <<'AB'
import "abla/json"
class Server { fun port(): int = 8080 }
fun logPort(server: Server): Json = $json {"port": server.port()}
fun main { val x = !false }
AB

reject 1 <<'AB'
import "abla/http"
class Store(val items: Map<string, int>)
fun show(req: HttpRequest, state: Store): HttpResponse = httpText("ok")
fun main {
    val router = httpContextRouter<Store>()
    router.get("/", show)
}
AB
has 'The handler for `HttpContextRouter<Store>.get` needs `var state: Store` as parameter 2.'
if grep -E '^(error|help).*__abla_' "$tmp/errors"; then exit 1; fi
sed 's/, state: Store/, var state: Store/' "$tmp/main.ab" >"$tmp/fixed.ab"
"$compiler" --emit-llvm "$tmp/fixed.ab" >/dev/null

reject 1 <<'AB'
import "abla/process"
fun stopServer(server: ChildProcess) { defer { server.stop() } }
fun main {}
AB
has 'Its last expression returns `int`.'
has 'val status = ...'
accept <<'AB'
import "abla/process"
fun stopServer(server: ChildProcess) { defer { val status = server.stop() } }
fun main {}
AB

reject 1 <<'AB'
import "abla/http/event"
fun main {
    val opts = httpEventServerOptions()
    opts.drainTimeoutMilliseconds = 500
}
AB
has '.copy(drainTimeoutMilliseconds = ...)'
accept <<'AB'
import "abla/http/event"
fun main { val opts = httpEventServerOptions().copy(drainTimeoutMilliseconds = 500) }
AB
reject 1 <<'AB'
class Custom(val n: int) { fun copy(): int = n }
fun main { val x = Custom(1); x.n = 2 }
AB
has 'member.immutable:Custom.n'
if grep -F '.copy(' "$tmp/errors"; then exit 1; fi

reject 1 <<'AB'
import "abla/http"
import "abla/http/json"
import "abla/result"
fun bad(req: HttpRequest): bool = req.parseJson() is Err
fun main {}
AB
has 'For `JsonParseResult`, bind the result once, check `.succeeded` and read `.error` on failure.'

reject 1 <<'AB'
import "abla/http"
import "abla/http/json"
import "abla/json"
fun main { val response = httpJson($json {"ok": true}) }
AB
has 'Use `httpJsonValue` from `abla/http/json`'
reject 1 <<'AB'
class Json {}
fun httpJson(text: string) {}
fun main { httpJson(Json()) }
AB
if grep -F 'httpJsonValue' "$tmp/errors"; then exit 1; fi

status=0
"$compiler" build "$tmp/main.ab" --release 2>"$tmp/errors" || status=$?
[[ $status == 2 ]]
has 'ablac build is already optimized'

cat >"$tmp/page.ab" <<'AB'
@wasmImport("stock")
trusted noescape extern:"c" fun fetchStock(): void
@export("refresh")
fun refresh(): void = trusted("The page supplies a no-argument request callback") {
    fetchStock()
}
AB
cat >"$tmp/driver.ab" <<'AB'
import "abla/wasm/build"
val built = #wasmBuildModule("stock", "page.ab", "stock.wasm", fast = true, cache = false)
fun main: int = if (built) 0 else 1
AB
(cd "$tmp" && "$compiler" build driver.ab --fast --wasm-imports -o driver 2>errors)
has 'imports 1 host function:'

# A local taken from a map and checked for expiry is a view. Changing
# the signature to a non-nullable borrow would lose the missing case.
reject 1 <<'AB'
class Visit(var untilMs: int)
class Board(val sessions: Map<string, Visit>)
fun session(board: Board, id: string, now: int): Visit? {
    val visit = board.sessions.get(id) ?? return null
    if (visit.untilMs <= now) return null
    visit
}
fun main {}
AB
has 'the value returned here borrows from `board`'
has 'return a new value, for example a copy of the fields you need'
if grep -F 'declare it so' "$tmp/errors"; then exit 1; fi
accept <<'AB'
class Visit(var untilMs: int)
class Board(val sessions: Map<string, Visit>)
fun session(board: Board, id: string, now: int): Visit? {
    val visit = board.sessions.get(id) ?? return null
    if (visit.untilMs <= now) return null
    Visit(visit.untilMs)
}
fun main {}
AB

reject 4 <<'AB'
import "abla/http"
import "abla/http/json"
fun read(req: HttpRequest, reply: HttpResponse) {
    req.form("name")
    val fields = req.cookies
    reply.cookie("sid", "value")
    req.parseJson().stringOrNull("name")
}
fun main {}
AB
has 'import "abla/http/form" and call `.parseForm()`'
has 'Match the whole cookie name and reject duplicate session cookies.'
has 'Include an `HttpHeader` named `Set-Cookie`'
has 'call `.stringOrNull` on `.value`'
reject 4 <<'AB'
class HttpRequest()
class HttpResponse()
class JsonParseResult()
fun main {
    HttpRequest().form("name")
    val fields = HttpRequest().cookies
    HttpResponse().cookie("sid", "value")
    JsonParseResult().stringOrNull("name")
}
AB
if grep -Eq 'parseForm|duplicate session cookies|Set-Cookie|Check .\.succeeded' "$tmp/errors"; then exit 1; fi

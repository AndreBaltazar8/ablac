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

#!/usr/bin/env bash
# examples/todo-http-server.ab, the to-do list server whose list is a context the server owns (httpContextRouter), built and run on
# an ephemeral loopback port (argument 0); the clients are bash on /dev/tcp, one connection per request. Checked: to-dos added by
# POST are listed in order with their ids; one is marked done and one removed; the counts follow; an empty or multi-line to-do is
# 400, an unknown id 404 and an unknown path 404; and a second server starts with an empty list.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
mkdir -p "$project_root/build"
t=$(mktemp -d "$project_root/build/todo-example.XXXXXX")
export ABLA_SYSROOT=$project_root
server=
cleanup() { [[ -z $server ]] || kill "$server" 2> /dev/null || true; rm -rf -- "$t"; }
trap cleanup EXIT
failures=0
fail() { printf 'todo example: %s\n' "$1" >&2; failures=$((failures + 1)); }
"$compiler" build "$project_root/examples/todo-http-server.ab" -o "$t/server" --fast --no-cache > "$t/build.log" 2>&1 || { cat "$t/build.log" >&2; fail "the example did not build"; exit 1; }
start() {
    [[ -z $server ]] || { kill "$server" 2> /dev/null || true; wait "$server" 2> /dev/null || true; }
    : > "$t/out"
    "$t/server" 0 > "$t/out" 2> /dev/null & server=$!
    local i
    for i in $(seq 1 600); do [[ -s $t/out ]] && break; sleep 0.1; done
    port=$(sed -n 's|^todo server on http://127.0.0.1:\([0-9]*\)$|\1|p' "$t/out" | head -n 1)
    [[ -n $port ]] || { fail "the server did not start ($(head -c 200 "$t/out"))"; exit 1; }
}
# send METHOD PATH [BODY]: the status code, then the body (lines joined by `|`)
send() {
    local answer body=${3:-}
    answer=$(timeout 5 bash -c "exec 3<>/dev/tcp/127.0.0.1/$port; printf '%s %s HTTP/1.1\r\nHost: a\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s' '$1' '$2' ${#body} '$body' >&3; cat <&3" 2> /dev/null || echo TIMEOUT)
    local status rest
    status=$(head -n 1 <<< "$answer" | cut -d ' ' -f 2)
    rest=$(tr -d '\r' <<< "$answer" | sed '1,/^$/d' | paste -sd '|')
    printf '%s %s\n' "$status" "$rest"
}

start
[[ $(send GET /todos) == '200 ' ]] || fail "a new server's list was not empty ($(send GET /todos))"
[[ $(send POST /todos 'buy milk') == '201 1' ]] || fail "the first to-do did not get id 1"
[[ $(send POST /todos 'write tests') == '201 2' ]] || fail "the second to-do did not get id 2"
[[ $(send POST /todos 'call home') == '201 3' ]] || fail "the third to-do did not get id 3"
[[ $(send GET /todos) == '200 1 [ ] buy milk|2 [ ] write tests|3 [ ] call home' ]] || fail "the list was not the three to-dos in order ($(send GET /todos))"
[[ $(send POST /todos/2/done) == '200 done' ]] || fail "to-do 2 was not marked done"
[[ $(send DELETE /todos/1) == '200 removed' ]] || fail "to-do 1 was not removed"
[[ $(send GET /todos) == '200 2 [x] write tests|3 [ ] call home' ]] || fail "the list did not show the change ($(send GET /todos))"
[[ $(send GET /stats) == '200 open 1 done 1' ]] || fail "the counts were wrong ($(send GET /stats))"
[[ $(send POST /todos '') == 400* ]] || fail "an empty to-do was not 400"
[[ $(send POST /todos $'two\nlines') == 400* ]] || fail "a two-line to-do was not 400"
[[ $(send POST /todos/9/done) == 404* ]] || fail "an unknown id was not 404"
[[ $(send DELETE /todos/1) == 404* ]] || fail "a removed id was not 404"
[[ $(send GET /nowhere) == 404* ]] || fail "an unknown path was not 404"
[[ $(send POST /todos 'four') == '201 4' ]] || fail "ids were reused after a removal"
start
[[ $(send GET /stats) == '200 open 0 done 0' ]] || fail "a second server did not start with an empty list"

[[ $failures == 0 ]] || { printf 'todo example: %d failure(s)\n' "$failures" >&2; exit 1; }
echo "todo example: to-dos are added, listed, finished and removed through the server's context, bad input is refused, and each server has its own list"

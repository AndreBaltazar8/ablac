#!/usr/bin/env bash
# An HttpsEventServer (abla/http/event/tls) in worker threads (tests/cases/https-workers):
#   tables: threads that encode and decode HTTP/2 headers at once get the same bytes as one thread, while collections stop them (as it
#     is, with a small collection growth, and with ABLA_GC_STRESS=1, where every safe point collects and what is freed is poisoned);
#   server: three workers on one port answer curl and h2load over HTTP/1.1 and h2c, and each serves a share;
#   and hpackStaticFields, which abla/http/h2/hpack marks @threadShared, is only read after its initializer.
# Usage: tools/test-https-workers.sh [compiler]. Needs curl and h2load (nix-shell provides them).
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/https-workers
rm -rf "$out"
mkdir -p "$out"
fail() { echo "https workers: $*" >&2; exit 1; }
for tool in curl h2load; do command -v "$tool" > /dev/null || fail "$tool is needed (nix-shell provides it)"; done

# Every line naming the shared array is its declaration, a comment, or a read of an element that is not assigned.
hpack=stdlib/abla/http/h2/hpack/entry.ab
grep -q '^private @threadShared val hpackStaticFields: array<HpackField> = hpackBuildStaticFields()$' "$hpack" || fail "$hpack: hpackStaticFields is not the private value reviewed"
grep -q '^class HpackField(val name: string, val value: string, val sensitive: bool = false)$' "$hpack" || fail "$hpack: HpackField can change"
others=$(grep 'hpackStaticFields' "$hpack" | grep -vE '^ *//|^private @threadShared val ' | sed -E 's/hpackStaticFields\[[a-z]+( - 1)?\](\.name|\.value)?( ==|$|\) return)//g' | grep 'hpackStaticFields' || true)
[[ -z $others ]] || fail "$hpack uses hpackStaticFields other than to read an element: $others"

builds=()
for name in tables server; do
    "$compiler" build "tests/cases/https-workers/$name.ab" -o "$out/$name" --no-cache > "$out/$name.build.log" 2>&1 &
    builds+=("$!:$name")
done
for build in "${builds[@]}"; do wait "${build%%:*}" || { cat "$out/${build#*:}.build.log" >&2; fail "${build#*:} did not build"; }; done

runs=()
for mode in ABLA_GC_TRACE=0 ABLA_GC_GROWTH=1048576 ABLA_GC_STRESS=1; do
    ( export "$mode"; exec tools/run-limited.sh "$out/tables" ) > "$out/tables-${mode%=*}.log" 2>&1 &
    runs+=("$!:$mode")
done
for run in "${runs[@]}"; do
    status=0
    wait "${run%%:*}" || status=$?
    mode=${run#*:}
    [[ $status -eq 42 ]] && grep -q '^https workers tables ok$' "$out/tables-${mode%=*}.log" || { cat "$out/tables-${mode%=*}.log" >&2; fail "tables under $mode: status $status"; }
done
echo "https workers: threads share the HPACK tables, under collection"

mkfifo "$out/stop"
"$out/server" 3 < "$out/stop" > "$out/server.log" 2>&1 &
server=$!
trap 'kill "$server" 2> /dev/null || true' EXIT
exec 9> "$out/stop"
port=
for _ in $(seq 600); do
    port=$(sed -n 's/^listening //p' "$out/server.log")
    [[ -n $port ]] && break
    kill -0 "$server" 2> /dev/null || break
    sleep 0.1
done
[[ -n $port ]] || { cat "$out/server.log" >&2; fail "the server did not start"; }

# Each client sends a value of its own, over new connections, and gets that value back.
clients=()
for client in 1 2 3 4 5 6; do
    protocol=--http1.1
    [[ $((client % 2)) -eq 0 ]] || protocol=--http2-prior-knowledge
    ( for request in 1 2 3 4 5 6 7 8; do
        body=$(curl -sS -m 20 "$protocol" -H "X-Client: client-$client-$request" "http://127.0.0.1:$port/") || exit 1
        [[ ${body#* } == "GET / client-$client-$request" ]] || { echo "$protocol: '$body' for client-$client-$request" >&2; exit 1; }
    done ) &
    clients+=("$!")
done
for client in "${clients[@]}"; do wait "$client" || fail "a curl client got another answer"; done

load() {   # load LABEL ARGS...: 6000 requests over 32 connections, every one a 200
    local label=$1
    shift
    timeout 60 h2load -n 6000 -c 32 -t 2 -H 'x-client: load' "$@" "http://127.0.0.1:$port/" > "$out/$label.log" 2>&1 || { cat "$out/$label.log" >&2; fail "h2load ($label)"; }
    grep -q '^status codes: 6000 2xx' "$out/$label.log" || { cat "$out/$label.log" >&2; fail "h2load ($label): not 6000 answers of 200"; }
}
load http1 --h1 &
first=$!
load h2c -m 10 &
second=$!
wait "$first" || exit 1
wait "$second" || exit 1

exec 9>&-
status=0
wait "$server" || status=$?
trap - EXIT
[[ $status -eq 0 ]] || { cat "$out/server.log" >&2; fail "the server ended with status $status"; }
served=$(sed -n 's/^served //p' "$out/server.log")
read -r a b c <<< "$served"
[[ $((a + b + c)) -eq 12048 && $a -gt 0 && $b -gt 0 && $c -gt 0 ]] || fail "the workers served '$served' requests, wanted 12048 in all and some by each"
echo "https workers: three workers on one port answered 12048 requests over HTTP/1.1 and h2c ($served)"

#!/usr/bin/env bash
# An HttpsEventServer (abla/http/event/tls) in worker threads (tests/cases/https-workers):
#   tables: threads that encode and decode HTTP/2 headers at once get the same bytes as one thread, while collections stop them (as it
#     is, with a small collection growth, and with ABLA_GC_STRESS=1, where every safe point collects and what is freed is poisoned);
#   server: three workers on one port answer curl and h2load over HTTP/1.1 and HTTP/2, in cleartext and over TLS, and each serves a share;
#   random: a source given to cryptoSetRandom (abla/crypto/rsa) serves the thread that set it, survives a collection, and stops any
#     other thread that asks for random bytes or sets one, with status 101; without one, workers use the system's; at compile time
#     (random-build) the same holds;
#   and hpackStaticFields, which abla/http/h2/hpack marks @threadShared, is only read after its initializer.
# Usage: tools/test-https-workers.sh [compiler]. Needs openssl, curl and h2load (nix-shell provides them).
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/https-workers
rm -rf "$out"
mkdir -p "$out"
fail() { echo "https workers: $*" >&2; exit 1; }
for tool in openssl curl h2load; do command -v "$tool" > /dev/null || fail "$tool is needed (nix-shell provides it)"; done

# Every line naming the shared array is its declaration, a comment, or a read of an element that is not assigned.
hpack=stdlib/abla/http/h2/hpack/entry.ab
grep -q '^private @threadShared val hpackStaticFields: array<HpackField> = hpackBuildStaticFields()$' "$hpack" || fail "$hpack: hpackStaticFields is not the private value reviewed"
grep -q '^class HpackField(val name: string, val value: string, val sensitive: bool = false)$' "$hpack" || fail "$hpack: HpackField can change"
others=$(grep 'hpackStaticFields' "$hpack" | grep -vE '^ *//|^private @threadShared val ' | sed -E 's/hpackStaticFields\[[a-z]+( - 1)?\](\.name|\.value)?( ==|$|\) return)//g' | grep 'hpackStaticFields' || true)
[[ -z $others ]] || fail "$hpack uses hpackStaticFields other than to read an element: $others"

builds=()
for name in tables server random; do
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

random() {   # random STATUS TEXT CASE [ENVIRONMENT]: the case ends with that status and prints that line
    local status=0
    env ABLA_GC_TRACE=0 ${4:-} tools/run-limited.sh "$out/random" "$3" > "$out/random-$3.log" 2>&1 || status=$?
    [[ $status -eq $1 ]] && grep -qF "$2" "$out/random-$3.log" || { cat "$out/random-$3.log" >&2; fail "random $3 ${4:-}: status $status, wanted $1 and '$2'"; }
}
random 0 ok system
random 0 ok owner
random 0 ok collect
random 0 ok collect ABLA_GC_STRESS=1
random 101 'panic: a random source set with cryptoSetRandom can only be used by the thread that set it' other
random 101 'panic: a random source set with cryptoSetRandom can only be used by the thread that set it' ended
random 101 'panic: another thread already set a random source' second
[[ $(grep -c '^set$' "$out/random-second.log") -eq 1 ]] || { cat "$out/random-second.log" >&2; fail "random second: the first thread did not set its source"; }
# Two threads that set a source at once: never both. (The panic can end the process before the winner's "set" is printed.) With a load
# and a store in place of the compare-and-exchange, both do in about nine runs of ten.
for ((round = 0; round < 20; round++)); do
    random 101 'panic: another thread already set a random source' race
    sets=$(grep -c '^set$' "$out/random-race.log" || true)
    [[ $sets -le 1 ]] && ! grep -q "another thread's source" "$out/random-race.log" || { cat "$out/random-race.log" >&2; fail "two threads both set a random source"; }
done
echo "https workers: a random source serves only the thread that set it"

builds=()
for mode in interp jit auto; do
    ( ABLA_COMPILE_EVAL=$mode "$compiler" build tests/cases/https-workers/random-build/main.ab -o "$out/build-$mode" --no-cache > "$out/build-$mode.log" 2>&1 || { cat "$out/build-$mode.log" >&2; exit 1; }
      printed=$("$out/build-$mode")
      [[ $printed == 'ffff ffff 32 true' ]] || { echo "$printed" >&2; exit 1; } ) &
    builds+=("$!:$mode")
done
# The interpreter runs a thread's body on its own thread, so only native evaluation has another thread to stop.
# (Whether that thread still runs when the build stops decides which of two errors reports it.)
( ! ABLA_COMPILE_EVAL=jit "$compiler" build tests/cases/https-workers/random-build/thread.ab -o "$out/build-thread" --no-cache > "$out/build-thread.log" 2>&1 &&
    grep -qE '(panicked|error\[E_CT_PANIC\]): a random source set with cryptoSetRandom can only be used by the thread that set it' "$out/build-thread.log" || { cat "$out/build-thread.log" >&2; exit 1; } ) &
builds+=("$!:jit, from another thread")
for build in "${builds[@]}"; do wait "${build%%:*}" || fail "a random source at compile time (${build#*:})"; done
echo "https workers: a random source at compile time stays with its thread"

openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$out/rsa.key" 2> /dev/null
openssl req -x509 -new -key "$out/rsa.key" -out "$out/rsa.pem" -subj /CN=localhost -addext 'subjectAltName=DNS:localhost,IP:127.0.0.1' -days 2 2> /dev/null

serve() {   # serve LABEL SCHEME HTTP2-FLAG [CERTIFICATE KEY]: the server's checks, in a subshell of their own
    local label=$1 scheme=$2 http2=$3
    shift 3
    mkfifo "$out/$label.stop"
    "$out/server" 3 "$@" < "$out/$label.stop" > "$out/$label.log" 2>&1 &
    local server=$! port= status=0
    trap 'kill "$server" 2> /dev/null || true' EXIT
    exec 9> "$out/$label.stop"
    for _ in $(seq 600); do
        port=$(sed -n 's/^listening //p' "$out/$label.log")
        [[ -n $port ]] && break
        kill -0 "$server" 2> /dev/null || break
        sleep 0.1
    done
    [[ -n $port ]] || { cat "$out/$label.log" >&2; fail "$label: the server did not start"; }

    # Each client sends a value of its own, over new connections, and gets that value back.
    local clients=() client protocol request body version
    for client in 1 2 3 4 5 6; do
        protocol=--http1.1 version=1.1
        [[ $((client % 2)) -eq 0 ]] || protocol=$http2 version=2
        ( for request in 1 2 3 4 5 6 7 8; do
            body=$(curl -sS -m 20 --cacert "$out/rsa.pem" "$protocol" -w '%{http_version}' -H "X-Client: client-$client-$request" "$scheme://127.0.0.1:$port/") || exit 1
            [[ ${body#* } == "GET / client-$client-$request"$'\n'"$version" ]] || { echo "$protocol: '$body' for client-$client-$request" >&2; exit 1; }
        done ) &
        clients+=("$!")
    done
    for client in "${clients[@]}"; do wait "$client" || fail "$label: a curl client got another answer"; done

    # 6000 requests over 32 connections by each protocol, every one a 200.
    load() {
        local log=$out/$label-$1.log
        shift
        timeout 60 h2load -n 6000 -c 32 -t 2 -H 'x-client: load' "$@" "$scheme://127.0.0.1:$port/" > "$log" 2>&1 || { cat "$log" >&2; fail "$label: h2load"; }
        grep -q '^status codes: 6000 2xx' "$log" || { cat "$log" >&2; fail "$label: h2load: not 6000 answers of 200"; }
    }
    load http1 --h1 &
    local first=$!
    load http2 -m 10 &
    local second=$!
    wait "$first" || exit 1
    wait "$second" || exit 1

    exec 9>&-
    wait "$server" || status=$?
    trap - EXIT
    [[ $status -eq 0 ]] || { cat "$out/$label.log" >&2; fail "$label: the server ended with status $status"; }
    local served a b c
    served=$(sed -n 's/^served //p' "$out/$label.log")
    read -r a b c <<< "$served"
    [[ $((a + b + c)) -eq 12048 && $a -gt 0 && $b -gt 0 && $c -gt 0 ]] || fail "$label: the workers served '$served' requests, wanted 12048 in all and some by each"
    echo "https workers: $label: three workers on one port answered 12048 requests over HTTP/1.1 and HTTP/2 ($served)"
}
( serve cleartext http --http2-prior-knowledge ) &
clear=$!
( serve tls https --http2 "$out/rsa.pem" "$out/rsa.key" ) &
secure=$!
wait "$clear" || exit 1
wait "$secure" || exit 1

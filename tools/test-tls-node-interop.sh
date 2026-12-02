#!/usr/bin/env bash
# abla/tls/pure against Node.js (node:tls) on loopback, both ways, the counterpart of tools/test-tls-pure-interop.sh (which uses `openssl s_server` and `s_client`):
#   our client (tests/cases/tls-pure/interop.ab) against a node server, one run per certificate type (Ed25519, ECDSA P-256 and P-384, RSA-2048 with RSA-PSS), TLS 1.3 cipher suite
#   (AES-128-GCM, AES-256-GCM, ChaCha20-Poly1305) and key-exchange group (X25519; P-256, which makes the server send a HelloRetryRequest; for Ed25519 also P-384 and the hybrid
#   X25519MLKEM768): the handshake with the real certificate check, a request and its response, and the refusals (a wrong host name, another trust anchor, an expired certificate),
#   each of which node must see as an alert from our client;
#   a node client against our server (tests/cases/tls-pure/serve.ab) for the same suites and groups, session tickets (the ticket is taken again; a damaged one starts a full
#   handshake), ALPN, a client certificate (with and without one) and TLS 1.2.
# Node cannot send early data, so 0-RTT is not covered here; tools/tls-diff (flight.sh and cflight.sh, with node as a peer) covers the changed flights, the
# post-handshake messages, resumption with changed tickets and binders and early data records.
# Skipped, with a message, without node or an openssl that does TLS 1.3 and Ed25519. Usage:
#   tools/test-tls-node-interop.sh [compiler]
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
for tool in node openssl; do
    command -v "$tool" > /dev/null || { echo "tls-node interop: no $tool; skipped"; exit 0; }
done
mkdir -p build
out=$(mktemp -d "$root/build/tls-node.XXXXXXXX")
if ! openssl genpkey -algorithm ED25519 -out "$out/ed25519.key" 2> /dev/null; then
    echo 'tls-node interop: no openssl with Ed25519; skipped'
    exit 0
fi
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$out/p256.key" 2> /dev/null
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-384 -out "$out/p384.key" 2> /dev/null
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$out/rsa.key" 2> /dev/null
for kind in ed25519 p256 p384 rsa; do
    openssl req -x509 -new -key "$out/$kind.key" -out "$out/$kind.pem" -subj /CN=localhost -addext 'subjectAltName=DNS:localhost' -days 2 2> /dev/null
done
# a client certificate for the auth run (self-signed, the one certificate our server trusts)
openssl req -x509 -new -key "$out/p256.key" -out "$out/client.pem" -subj /CN=client -addext 'keyUsage=digitalSignature' -addext 'extendedKeyUsage=clientAuth' -days 2 2> /dev/null
pids=()
for program in interop serve; do
    "$compiler" build "tests/cases/tls-pure/$program.ab" -o "$out/$program" --no-cache > "$out/$program.build.log" 2>&1 &
    pids+=("$!")
done
for index in 0 1; do
    wait "${pids[$index]}" || { cat "$out"/*.build.log >&2; echo "tls-node interop: a program did not build" >&2; exit 1; }
done
server_pid=
cleanup() {
    local status=$?
    [[ -z $server_pid ]] || kill "$server_pid" 2> /dev/null || true
    if ((status == 0)); then rm -rf "$out"; else echo "tls-node interop: logs in $out" >&2; fi
}
trap cleanup EXIT
# listening FILE: the port in FILE's "listening PORT" line, once it is there; empty after 10 s.
listening() {
    local line wait_for
    for ((wait_for = 0; wait_for < 600; wait_for++)); do
        line=$(grep -m 1 '^listening [0-9]*$' "$1" 2> /dev/null || true)
        [[ -n $line ]] && { echo "${line#listening }"; return; }
        sleep 0.1
    done
}
# connectable PORT: succeeds once a connection to [::1]:PORT is accepted (a probe that is closed at once; node counts it as no handshake), tries for 10 s.
connectable() {
    local wait_for
    for ((wait_for = 0; wait_for < 100; wait_for++)); do
        if (exec 3<> "/dev/tcp/::1/$1") 2> /dev/null; then
            # node logs the closed probe as one "alert" line; wait for it, so that the alerts counted for the case start after it
            for ((wait_for = 0; wait_for < 20; wait_for++)); do
                (( $(grep -c '^alert ' "$out/server.log" || true) >= 1 )) && break
                sleep 0.1
            done
            probe_alerts=$(grep -c '^alert ' "$out/server.log" || true)
            return 0
        fi
        sleep 0.1
    done
    return 1
}
# keep_logs NAME: the server's log of the case that failed, kept next to the rest in $out.
keep_logs() {
    cp "$out/server.log" "$out/failed-$1.log" 2> /dev/null || true
    echo "tls-node interop: server log of the failed case: $out/failed-$1.log" >&2
}
stop_server() {
    kill "$server_pid" 2> /dev/null || true
    wait "$server_pid" 2> /dev/null || true
    server_pid=
}
start_node_server() {   # CERT KEY SUITE GROUP [VERSION]
    # The log is emptied here, not by the redirection of the background command (which happens in its own process, later): else the previous server's
    # "listening" line could still be in it when its port is read.
    : > "$out/server.log"
    node tools/tls-diff/node-interop.mjs server "$@" >> "$out/server.log" 2>&1 &
    server_pid=$!
    port=$(listening "$out/server.log")
    [[ -n $port ]] || { echo "tls-node interop: the node server did not start: $(head -3 "$out/server.log")" >&2; exit 1; }
}
start_serve() {   # MODE CERT KEY [more]
    : > "$out/serve.log"
    "$out/serve" "$@" >> "$out/serve.log" 2>&1 &
    server_pid=$!
    port=$(listening "$out/serve.log")
    [[ -n $port ]] || { echo "tls-node interop: our server did not start: $(head -3 "$out/serve.log")" >&2; exit 1; }
}
runs=0
probe_alerts=0
# Part 1: our client against a node server.
for kind in ed25519 p256 p384 rsa; do
    for suite in TLS_AES_128_GCM_SHA256:4865 TLS_AES_256_GCM_SHA384:4866 TLS_CHACHA20_POLY1305_SHA256:4867; do
        groups="X25519 prime256v1"
        [[ $kind == ed25519 ]] && groups="$groups secp384r1 X25519MLKEM768"
        for group in $groups; do
            start_node_server "$out/$kind.pem" "$out/$kind.key" "${suite%:*}" "$group"
            case_name="$kind-${suite%:*}-$group"
            # The server said it is listening; make sure the port takes connections before the client starts, and give a client that still could not connect
            # (nothing was sent: no handshake began, node saw nothing) two more tries, noted in $out/retries.log.
            connectable "$port" || { echo "tls-node interop ($case_name): port $port does not accept connections: $(head -3 "$out/server.log")" >&2; keep_logs "$case_name"; exit 1; }
            for attempt in 1 2 3; do
                result=$("$root/tools/run-limited.sh" "$out/interop" "$port" "$out/$kind.pem" "${suite#*:}" "$out/$([[ $kind == p256 ]] && echo rsa || echo p256).pem") && status=0 || status=$?
                [[ $result == *'tcp_connect'* ]] || break
                echo "$case_name: attempt $attempt: $result" >> "$out/retries.log"
                sleep 0.5
            done
            ((status == 0)) || { echo "tls-node interop ($case_name): $result" >&2; head -5 "$out/server.log" >&2; keep_logs "$case_name"; exit 1; }
            [[ $result == 'tls-pure interop ok'* ]] || { echo "tls-node interop ($case_name): $result" >&2; keep_logs "$case_name"; exit 1; }
            # node sees an alert for each refusal: the wrong host name, the unrelated trust anchor and the expired certificate
            for _ in $(seq 600); do (( $(grep -c '^alert ' "$out/server.log" || true) >= probe_alerts + 3 )) && break; sleep 0.1; done
            (( $(grep -c '^alert ' "$out/server.log" || true) >= probe_alerts + 3 )) || { echo "tls-node interop ($case_name): node saw fewer than 3 alerts:" >&2; cat "$out/server.log" >&2; keep_logs "$case_name"; exit 1; }
            stop_server
            runs=$((runs + 1))
        done
    done
    echo "client against node, $kind: ok"
done
echo "$runs handshakes (our client, a node server: 4 certificate types x 3 suites x 2 groups, and Ed25519 x 3 suites x P-384 and X25519MLKEM768)"
# Part 2: a node client against our server.
for kind in ed25519 p256 p384 rsa; do
    start_serve plain "$out/$kind.pem" "$out/$kind.key"
    for suite in TLS_AES_128_GCM_SHA256 TLS_AES_256_GCM_SHA384 TLS_CHACHA20_POLY1305_SHA256; do
        for group in X25519 prime256v1 secp384r1 X25519MLKEM768; do
            result=$(timeout 30 node tools/tls-diff/node-interop.mjs client "$port" "$out/$kind.pem" "$suite" "$group" "$suite") || { echo "tls-node interop (node client, $kind $suite $group): $result" >&2; exit 1; }
            [[ $result == 'client ok TLSv1.3'* ]] || { echo "tls-node interop (node client, $kind $suite $group): $result" >&2; exit 1; }
            runs=$((runs + 1))
        done
    done
    stop_server
    echo "node client against our server, $kind: ok"
done
start_serve tickets "$out/ed25519.pem" "$out/ed25519.key"
result=$(timeout 30 node tools/tls-diff/node-interop.mjs resume "$port" "$out/ed25519.pem") || { echo "tls-node interop (tickets): $result" >&2; exit 1; }
[[ $result == 'resume ok reused=true ticket='*' damaged-reused=0' ]] || { echo "tls-node interop (tickets): $result" >&2; exit 1; }
stop_server
echo "tickets: the ticket is taken again, and no byte of it can be changed ($result)"
start_serve alpn "$out/ed25519.pem" "$out/ed25519.key"
result=$(timeout 30 node tools/tls-diff/node-interop.mjs alpn "$port" "$out/ed25519.pem") || { echo "tls-node interop (alpn): $result" >&2; exit 1; }
[[ $result == 'alpn ok h2' ]] || { echo "tls-node interop (alpn): $result" >&2; exit 1; }
stop_server
echo "alpn: h2"
start_serve auth "$out/ed25519.pem" "$out/ed25519.key" "$out/client.pem"
result=$(timeout 30 node tools/tls-diff/node-interop.mjs auth "$port" "$out/ed25519.pem" "$out/client.pem" "$out/p256.key") || { echo "tls-node interop (auth): $result" >&2; exit 1; }
[[ $result == 'auth ok'* ]] || { echo "tls-node interop (auth, with a certificate): $result" >&2; exit 1; }
result=$(timeout 30 node tools/tls-diff/node-interop.mjs auth "$port" "$out/ed25519.pem" none none) || true
[[ $result == 'auth refused'* ]] || { echo "tls-node interop (auth, without a certificate): $result" >&2; exit 1; }
stop_server
echo "client certificate: accepted with one, refused without"
for kind in p256 rsa; do
    start_serve plain "$out/$kind.pem" "$out/$kind.key"
    for suite in ECDHE-ECDSA-AES128-GCM-SHA256 ECDHE-RSA-AES128-GCM-SHA256 ECDHE-ECDSA-AES256-GCM-SHA384 ECDHE-RSA-AES256-GCM-SHA384 ECDHE-ECDSA-CHACHA20-POLY1305 ECDHE-RSA-CHACHA20-POLY1305; do
        [[ $kind == p256 && $suite == *RSA* ]] && continue
        [[ $kind == rsa && $suite == *ECDSA* ]] && continue
        result=$(timeout 30 node tools/tls-diff/node-interop.mjs tls12 "$port" "$out/$kind.pem" "$suite") || { echo "tls-node interop (TLS 1.2 $kind $suite): $result" >&2; exit 1; }
        [[ $result == 'tls12 ok'* ]] || { echo "tls-node interop (TLS 1.2 $kind $suite): $result" >&2; exit 1; }
        runs=$((runs + 1))
    done
    stop_server
done
[[ ! -s $out/retries.log ]] || { echo "tls-node interop: connects that needed a retry:" >&2; cat "$out/retries.log" >&2; }
echo "tls-node interop ok ($runs handshakes)"

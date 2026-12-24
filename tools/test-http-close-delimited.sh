#!/usr/bin/env bash
set -euo pipefail
# Every way this test fails says why on standard error (a nightly run once failed it with an empty log): the
# client names each check that failed and what came back, and each step here names itself.
fail() { echo "HTTP close-delimited: $1" >&2; [[ -z ${2:-} || ! -s ${2:-} ]] || tail -n 20 "$2" >&2; exit 1; }
compiler=${1:-build/ablac}
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/build/http-close-delimited"
mkdir -p "$out"
rm -f "$out/ready"
# The clients trust the test certificate through SSL_CERT_FILE. Nixpkgs' OpenSSL
# reads NIX_SSL_CERT_FILE before it, and a Nix install sets that to the system
# bundle (CI does), so it would not see the certificate.
unset NIX_SSL_CERT_FILE
cp "$root/tests/vectors/crypto/test-keys/tls-server.pem" "$out/key.pem"
openssl req -x509 -new -key "$out/key.pem" -days 2 -subj /CN=localhost \
    -addext subjectAltName=DNS:localhost,IP:127.0.0.1 \
    -out "$out/cert.pem" 2> "$out/openssl.log" || fail 'openssl could not make the test certificate' "$out/openssl.log"
# The peer is an Abla program over raw sockets (tests/cases/http-close-delimited-peer):
# every HTTP byte is a literal in its source. Its TLS side is the pure TLS server
# (abla/tls/pure); the client under test is the pure HTTPS client of
# abla/http/tls, so both ends of the TLS cases are OpenSSL (what the cases check is
# the HTTP framing above it, not TLS). The plain and async cases use no TLS at all.
"$compiler" build "$root/tests/cases/http-close-delimited-peer/peer.ab" -o "$out/peer" --fast > "$out/peer-build.log" 2>&1 ||
    fail 'the peer did not build' "$out/peer-build.log"
# Only the resolver's configuration changes. The test serves DNS on
# loopback at the port passed to httpsClient, without any system lookup.
lib="$out/stdlib"
mkdir -p "$lib"
cp -R "$root/stdlib/." "$lib/"
sed 's@dnsResolve(host, timeoutMilliseconds, deadline = deadline)@dnsResolve(host, timeoutMilliseconds, "127.0.0.1", port, "/nonexistent/resolv.conf", "/nonexistent/hosts", deadline)@' \
    "$root/stdlib/abla/dns/entry.ab" >"$lib/abla/dns/entry.ab"
grep -Fq 'dnsResolve(host, timeoutMilliseconds, "127.0.0.1", port,' "$lib/abla/dns/entry.ab" || fail 'local DNS configuration missing'
peer_pid=
trap 'if [[ -n $peer_pid ]]; then kill "$peer_pid" 2>/dev/null || true; wait "$peer_pid" 2>/dev/null || true; fi' EXIT
# run_client [peer argument...]: start a peer (hard timeout 120 s), build the client for
# its ports and set status to the client's exit status; the peer is stopped afterwards.
run_client() {
    rm -f "$out/ready"
    timeout 120 "$out/peer" "$out/ready" "$out/cert.pem" "$out/key.pem" "$@" &
    peer_pid=$!
    for _ in $(seq 1 3000); do [[ -e $out/ready ]] && break; sleep 0.02; done
    [[ -e $out/ready ]] || fail "the peer did not publish its ports in 60 s ($( kill -0 "$peer_pid" 2>/dev/null && echo 'still running' || echo 'it has exited'))"
    read -r plain_port tls_port < "$out/ready" || fail "the peer's ready file is not one line of two ports: $(head -c 100 "$out/ready")"
    sed -e "s/39092/$plain_port/g" -e "s/39093/$tls_port/g" \
        "$root/tests/cases/http-close-delimited/main.ab" > "$out/main.ab"
    ABLA_STDLIB="$lib" "$compiler" build "$out/main.ab" -o "$out/main" --fast > "$out/client-build.log" 2>&1 || fail 'the client did not build' "$out/client-build.log"
    status=0
    SSL_CERT_FILE="$out/cert.pem" "$out/main" || status=$?
    # The peer serves until it is stopped: one that has already ended (a crash, its 120 s limit) is said, with its status.
    if ! kill -0 "$peer_pid" 2>/dev/null; then
        peer_status=0; wait "$peer_pid" 2>/dev/null || peer_status=$?
        echo "HTTP close-delimited: the peer ended by itself while the client ran (status $peer_status)" >&2
    else
        kill "$peer_pid" 2>/dev/null || true
        wait "$peer_pid" 2>/dev/null || true
    fi
    peer_pid=
}
# Control: a peer that sends a different body must make the client program fail (its "close failed" line is expected).
echo 'HTTP close-delimited: the control, against a peer with a wrong body; the client must fail its close check' >&2
run_client wrong
[[ $status -ne 42 ]] || fail 'the client passed against a wrong peer'
run_client
[[ $status -eq 42 ]] || fail "the client exited $status, not 42 (the checks that failed are named above)"
echo 'HTTP close-delimited bodies, TLS, async, limits and bodyless responses passed'

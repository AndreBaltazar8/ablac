#!/usr/bin/env bash
# ML-KEM-768 (abla/crypto/mlkem) and the X25519MLKEM768 hybrid of abla/tls/pure against Go's crypto/mlkem and crypto/tls (Go 1.24 or later):
#   kem   tools/mlkem-go/gen.go writes keys from seeds, encapsulations from fixed messages, decapsulations, ciphertexts with a byte changed (implicit rejection; every byte of
#         the first ciphertext of each of the first 3 keys), random ciphertexts, wrong lengths and encapsulation-key checks (lengths, a coefficient at q-1, q, q+1, 4095);
#         tools/mlkem-go/verify.ab checks every answer of ours against Go's.
#   tls   our server and our client against Go's server and client with only X25519MLKEM768 offered (so the handshake only works if both ends derive the same secret),
#         and with other group lists (X25519 only, hybrid and X25519): Go reports the group it negotiated.
# ML-KEM-1024 is not in abla/crypto/mlkem (768 only), so it is not covered. Usage: tools/test-mlkem-go-differential.sh [compiler] [keys] [random ciphertexts per key] [seed]
set -euo pipefail
compiler=${1:-build/ablac}
keys=${2:-100}
randoms=${3:-50}
seed=${4:-1}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
for tool in go openssl; do command -v $tool > /dev/null || { echo "mlkem-go: needs $tool; skipped"; exit 0; }; done
mkdir -p build
out=$(mktemp -d "$root/build/mlkem-go.XXXXXXXX")
pids=()
trap 'for p in "${pids[@]}"; do kill "$p" 2> /dev/null || true; done; rm -rf "$out"' EXIT
(cd tools/mlkem-go && go build -o "$out/gen" gen.go && go build -o "$out/tlspeer" tlspeer.go)
"$compiler" build tools/mlkem-go/verify.ab -o "$out/verify" --no-cache > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
"$out/gen" "$seed" "$keys" "$randoms" > "$out/cases.txt"
"$out/verify" "$out/cases.txt"
# ---- the hybrid in TLS 1.3
"$compiler" build tools/tls-diff/server.ab -o "$out/server" --no-cache > "$out/build-server.log" 2>&1 || { cat "$out/build-server.log" >&2; exit 1; }
"$compiler" build tools/tls-diff/flight-client.ab -o "$out/client" --no-cache > "$out/build-client.log" 2>&1 || { cat "$out/build-client.log" >&2; exit 1; }
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$out/k.pem" -out "$out/c.pem" -subj /CN=localhost -addext subjectAltName=DNS:localhost -days 2 2> /dev/null
base=${MLKEM_GO_PORT:-29500}
failures=0
# Go's server offers GROUPS; our client connects COUNT times and must get GROUP.
expect() { # label output want count
    local got
    got=$(grep -c "ok group=$3 version=304" <<< "$2" || true)
    if [[ $got -ne $4 ]]; then echo "FAIL $1: wanted $4 x group=$3, got: $(tr '\n' '|' <<< "$2")"; failures=$((failures + 1)); else echo "ok   $1: $4 handshakes, group=$3"; fi
}
n=0
for case in "x25519mlkem768 x25519mlkem768" "x25519mlkem768,x25519 x25519mlkem768" "x25519 x25519" "x25519,x25519mlkem768 x25519mlkem768"; do
    set -- $case
    port=$((base + n++))
    "$out/tlspeer" server "$port" "$out/c.pem" "$out/k.pem" 3 "$1" > "$out/go-server.out" 2>&1 &
    pid=$!
    pids+=("$pid")
    for ((w = 0; w < 50; w++)); do grep -q listening "$out/go-server.out" && break; sleep 0.1; done
    "$out/client" "$port" 3 "$out/c.pem" > /dev/null 2>&1 || true
    wait "$pid" || true
    expect "our client, Go server offering $1" "$(grep '^SERVER' "$out/go-server.out")" "$2" 3
done
# Our server (the default groups: the hybrid first) against Go's client offering GROUPS.
for case in "x25519mlkem768 x25519mlkem768" "x25519mlkem768,x25519 x25519mlkem768" "x25519 x25519"; do
    set -- $case
    port=$((base + n++))
    "$out/server" "$out/c.pem" "$out/k.pem" "$port" > "$out/our-server.out" 2>&1 &
    pids+=("$!")
    for ((w = 0; w < 50; w++)); do grep -q listening "$out/our-server.out" && break; sleep 0.1; done
    result=$("$out/tlspeer" client "$port" "$out/c.pem" 3 "$1" 2>&1 || true)
    expect "Go client offering $1, our server" "$(grep '^CLIENT' <<< "$result")" "$2" 3
    kill "${pids[-1]}" 2> /dev/null || true
done
echo "mlkem-go tls: $failures failures"
[[ $failures -eq 0 ]]

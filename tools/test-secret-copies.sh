#!/usr/bin/env bash
# No copy of a secret is left in memory once the strings that hold it are wiped (tests/cases/crypto-pure/secret-copies.ab): hashes of secrets, HMAC, HKDF and the TLS key
# schedules, PBKDF2, key agreements and the random bytes they start from, signatures, BigNumber, RSA (load, sign, decrypt, export, generate), encrypted keys,
# TLS identities, and whole handshakes of TLS 1.3 and 1.2, resumed ones too. Linux x86-64 (it reads /proc/self/maps). Usage: tools/test-secret-copies.sh [compiler]
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/secret-copies
rm -rf "$out"
mkdir -p "$out"
if [[ $(uname -sm) != 'Linux x86_64' ]]; then echo 'secret copies: reads the memory of a Linux x86-64 process; skipped'; exit 0; fi
if ! command -v openssl > /dev/null || ! openssl genpkey -algorithm ED25519 -out "$out/ed25519.key" 2> /dev/null; then
    echo 'secret copies: no openssl with Ed25519; skipped'
    exit 0
fi
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$out/p256.key" 2> /dev/null
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-384 -out "$out/p384.key" 2> /dev/null
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$out/rsa.key" 2> /dev/null
for name in ed25519 p256 p384 rsa; do
    openssl req -x509 -key "$out/$name.key" -subj /CN=localhost -addext subjectAltName=DNS:localhost -days 30 -out "$out/$name.pem" 2> /dev/null
done
openssl pkcs8 -topk8 -v2 aes-256-cbc -passout pass:secret -in "$out/rsa.key" -out "$out/rsa.enc.key"
openssl pkcs8 -topk8 -v2 aes-256-cbc -v2prf hmacWithSHA512 -passout pass:secret -in "$out/rsa.key" -out "$out/rsa.wide.key"
openssl pkcs12 -export -inkey "$out/p256.key" -in "$out/p256.pem" -passout pass:secret -out "$out/p256.p12"

# The TLS machines' secrets are private to their modules: a copy of the library opens them to the test.
. "$root/tools/lib/tls-open-stdlib.sh"
tls_open_stdlib "$root" "$out"
ABLA_STDLIB="$root/$out/stdlib-open" "$compiler" build tests/cases/crypto-pure/secret-copies.ab -o "$out/secret-copies" --stdlib-internals --no-cache

run() { "$root/tools/run-limited.sh" "$out/secret-copies" "$1" "$out"; }
# The scan finds a planted copy of each form, or a clean result would mean nothing.
control=$(run control)
for form in 'bytes (6).* bytes=' 'ints (4).* ints=' 'reversed (4).* reversed/u64be=' 'words (4).* u32be-ints='; do
    grep -q -- "$form" <<< "$control" || { echo "secret copies: the control's \"$form\" was not found" >&2; echo "$control" >&2; exit 1; }
done
failed=0
group() { # label, modes
    local label=$1 mode result bad=0
    shift
    for mode in "$@"; do
        result=$(run "$mode") || { echo "secret copies: $mode stopped: $result" >&2; bad=1; continue; }
        # A line that starts with a space says an operation failed, so that nothing was tested.
        if ! grep -q -- "^$mode"$'\tTOTAL\t0$' <<< "$result" || grep -q '^  ' <<< "$result"; then
            grep -v $'\tclean$' <<< "$result" >&2
            bad=1
        fi
    done
    if (( bad )); then failed=1; echo "FAIL secret copies: $label" >&2; else echo "ok   secret copies: $label ($# modes)"; fi
}
group 'hashes and HMAC' sha384 sha512 sha256s hmac1 hmac256 hmac384 hmac512 pbkdf2
group 'HKDF and the TLS key schedules' extract256 extract384 expand256 expand384 hkdf tls256 tls384 tls12-256 tls12-384
group 'key agreement' x25519 p256ecdh p384ecdh mlkem mlkemrandom hybrid gen25519 gen256 gen384 genhybrid
group 'signatures, numbers and AEAD' ed25519 ed25519pub p256sign p384sign bignum bignumle gcmopen
group 'RSA' rsaload rsapem rsasign rsapss rsaoaep rsapkcs1 rsagen
group 'encrypted keys and identities' pkcs8 pkcs8wide pkcs12 ided idec idec384 idrsa
group 'handshakes' shake13 shake13-384 shake13-t shake13-384-t shake12 shake12-384
exit $failed

#!/usr/bin/env bash
# Structural fuzzing of abla/crypto/x509's DER parser against OpenSSL (node's X509Certificate, then `openssl x509` for what ours takes): tools/x509-node/fuzz.mjs changes
# seed certificates (RSA, P-256, Ed25519, a leaf under a CA with name constraints) one place at a time in the DER tree (non-minimal and indefinite lengths, overlong
# tags, integers with redundant or missing sign bytes, bad UTF8String/BMPString contents, OIDs with overlong arcs, BOOLEANs, duplicated extensions, bad times, ...),
# adds every prefix of three of them and every single-byte deletion of one, and compares what each side takes. Anything ours takes that OpenSSL refuses, any field
# that differs where both take it, and any crash or hang is a FINDING and fails the run. About 40 s for 12000 mutants; not part of the suite.
# Usage: tools/test-x509-node-fuzz.sh [compiler] [mutants] [seed]
set -euo pipefail
compiler=${1:-build/ablac}
mutants=${2:-12000}
seed=${3:-1}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
for tool in node openssl; do command -v $tool > /dev/null || { echo "x509-node: needs $tool; skipped"; exit 0; }; done
mkdir -p build
out=$(mktemp -d "$root/build/x509-node.XXXXXXXX")
trap 'rm -rf "$out"' EXIT
"$compiler" build tools/x509-node/parse.ab -o "$out/parse" --no-cache > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
X509_NODE_TMP=$out timeout 900 node tools/x509-node/fuzz.mjs "$out/parse" "$mutants" "$seed"

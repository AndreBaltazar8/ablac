#!/usr/bin/env bash
# Structural fuzzing of the private key loader of abla/tls/pure (PKCS#8, PKCS#1 RSA, SEC1 EC, Ed25519, encrypted PKCS#8) against OpenSSL (node's createPrivateKey):
# tools/key-node/fuzz.mjs changes seed keys made by openssl with the DER mutations of tools/x509-node/dertree.mjs, adds every prefix of each key and every single-byte
# deletion of the short ones, and compares what each side reads. A key ours loads that OpenSSL cannot read (or reads as another key than the certificate's), and any crash or
# hang, is a FINDING and fails the run; keys OpenSSL reads and ours refuses are counted by mutation. About 1 minute for 4000 mutants; not part of the suite.
# Usage: tools/test-key-node-fuzz.sh [compiler] [mutants] [seed]
set -euo pipefail
compiler=${1:-build/ablac}
mutants=${2:-4000}
seed=${3:-1}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
for tool in node openssl; do command -v $tool > /dev/null || { echo "key-node: needs $tool; skipped"; exit 0; }; done
mkdir -p build
out=$(mktemp -d "$root/build/key-node.XXXXXXXX")
trap 'rm -rf "$out"' EXIT
"$compiler" build tools/key-node/parse.ab -o "$out/parse" --no-cache > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
KEY_NODE_TMP=$out timeout 900 node tools/key-node/fuzz.mjs "$out/parse" "$mutants" "$seed"

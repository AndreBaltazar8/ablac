#!/usr/bin/env bash
# PKCS#12 and PBES2 of abla/crypto/pbe against `openssl pkcs12`: tools/p12-node/fuzz.mjs builds PFX files of its own (bags of every kind, nested SafeContents, encrypted and
# plain safes with PBES2 under AES-128/192/256-CBC and PBKDF2 with five PRFs, a MAC with five digests) and damages them (salt, iterations, PRF, key length, cipher, IV, MAC
# algorithm/salt/iterations/digest length/absent/stale, nesting up to 12, up to 70 bags, structure mutations of the contents and the AuthenticatedSafe, with the MAC recomputed or
# not); a container ours opens that OpenSSL does not (or opens with other certificates), a crash or a hang is a FINDING and fails the run. Containers OpenSSL opens and ours
# refuses are counted by reason (limits and the SHA1/SHA256, PBES2-only choices are policy). About 8 minutes for 2500 cases; not part of the suite.
# Usage: tools/test-p12-node-fuzz.sh [compiler] [cases] [seed]
set -euo pipefail
compiler=${1:-build/ablac}
cases=${2:-2500}
seed=${3:-1}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
for tool in node openssl; do command -v $tool > /dev/null || { echo "p12-node: needs $tool; skipped"; exit 0; }; done
mkdir -p build
out=$(mktemp -d "$root/build/p12-node.XXXXXXXX")
trap 'rm -rf "$out"' EXIT
"$compiler" build tools/p12-node/parse.ab -o "$out/parse" --no-cache > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
P12_NODE_TMP=$out timeout 1500 node tools/p12-node/fuzz.mjs "$out/parse" "$cases" "$seed"

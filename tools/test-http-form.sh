#!/usr/bin/env bash
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
cd "$(dirname "${BASH_SOURCE[0]}")/.."
mkdir -p build
out=$(mktemp -d "$PWD/build/http-form.XXXXXXXX")
trap 'rm -rf "$out"' EXIT

"$compiler" build tools/http-form/check.ab -o "$out/check" --fast
"$out/check"
if ! command -v node >/dev/null; then
    echo "http-form: no node, skipping URLSearchParams comparison"
    exit 0
fi
"$compiler" build tools/http-form/compare.ab -o "$out/compare" --fast
node tools/http-form/compare.mjs "$out/compare"

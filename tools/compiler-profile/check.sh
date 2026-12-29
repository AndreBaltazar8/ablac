#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
cd "$here/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export ABLA_SYSROOT=$PWD ABLA_STDLIB=$PWD/stdlib ABLA_DEBUG=0
passes=$(awk -F'"' '/^val BOOTSTRAP_COMPILER_RELEASE_PASSES =$/ {getline; print $2}' src/toolchain.ab)
ABLA_COMPILER_BITCODE="$work/input.bc" ABLA_COMPILER_BITCODE_ONLY=1 \
    "${1:?stage 2 compiler}" build src/orc_main_static.ab --offline --no-cache -o "$work/check"
"$here/derive.sh" "$work/input.bc" "$work" "$passes"
cat "$work/digests"

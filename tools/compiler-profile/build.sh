#!/usr/bin/env bash
# Build exactly one release static compiler. Keep PGO out of user programs,
# the dynamic bootstrap and all other platforms.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
cd "$here/../.."
[[ $(uname -sm) == 'Linux x86_64' && -z ${ABLA_STATIC_TARGET:-} ]] || exit 2
# The independent release check can run outside the development shell.
if [[ -z ${IN_NIX_SHELL:-} ]]; then
    printf -v command_line "%q " "$here/build.sh" "$@"
    exec nix-shell shell.nix --run "$command_line"
fi
payload=${3:-build/orc-profile}
if [[ ! -s $payload/manifest || ! -s $payload/entry.ab || ! -s $payload/host.ab ]] ||
    ! (cd "$payload" && sha256sum --status -c manifest); then
    echo "static compiler: missing or damaged ORC payload. Run tools/compiler-profile/runtime.sh with dynamic stage 2 first." >&2
    exit 1
fi
export ABLA_SYSROOT=$PWD ABLA_STDLIB=$PWD/stdlib
[[ -n ${ABLA_STATIC_LLD_LIB:-} ]] || { echo "compiler profile: real lld shim required" >&2; exit 1; }
profile_bin=${ABLA_LLVM_TOOLS:?use the development shell}
profile_work=$(mktemp -d)
trap 'rm -rf "$profile_work"' EXIT
export profile_bin profile_work
ln -s "$here/use-opt.sh" "$profile_work/opt"
ln -s "$profile_bin/llc" "$profile_work/llc"
export ABLA_LLVM_TOOLS=$profile_work ABLA_RELEASE_PLAN_PLUGIN='' ABLA_CODEGEN_INPROCESS=0
export ABLA_LINK_DIRECT=0 ABLA_DEBUG=0
tools/build-static-compiler.sh "${1:?compiler}" "${2:?output}" "$payload/entry.ab"
[[ -s $profile_work/proof ]] || { echo "compiler profile: opt driver was bypassed" >&2; exit 1; }
cat "$profile_work/proof"
echo "PGO source=$(git rev-parse HEAD) artifact=$(sha256sum <"$2" | cut -d' ' -f1)"

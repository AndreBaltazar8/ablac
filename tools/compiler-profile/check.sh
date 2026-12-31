#!/usr/bin/env bash
# Checks that the profile applies to this tree's static compiler, through the
# release build's own opt driver and the compiler's own call of it.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
cd "$here/../.."
compiler=${1:?stage 2 compiler}
profile_bin=${ABLA_LLVM_TOOLS:?use the development shell}
profile_work=$(mktemp -d)
trap 'rm -rf "$profile_work"' EXIT
profile_check_only=1
export profile_bin profile_work profile_check_only
ln -s "$here/use-opt.sh" "$profile_work/opt"
ln -s "$profile_bin/llc" "$profile_work/llc"
export ABLA_SYSROOT=$PWD ABLA_STDLIB=$PWD/stdlib ABLA_DEBUG=0
# As in build.sh. The driver stops the build after its checks.
if ABLA_LLVM_TOOLS=$profile_work ABLA_RELEASE_PLAN_PLUGIN='' ABLA_CODEGEN_INPROCESS=0 ABLA_LINK_DIRECT=0 \
    "$compiler" build src/orc_main_static.ab --offline --no-cache -o "$profile_work/check" >"$profile_work/log" 2>&1; then
    echo 'compiler profile: the build went past the opt driver' >&2
    exit 1
fi
[[ -s $profile_work/accepted ]] || { cat "$profile_work/log" >&2; exit 1; }
grep '^PGO \(drift\|weight\|drop\) ' "$profile_work/log" || true
cat "$profile_work/accepted"

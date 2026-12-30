#!/usr/bin/env bash
# Produce the data for the profiled static entry with the verified dynamic stage 2.
set -euo pipefail
export LC_ALL=C
cd "$(dirname "$0")/../.."
producer=$(realpath "${1:?dynamic stage 2 compiler}")
out=${2:?payload directory}
[[ $(uname -sm) == 'Linux x86_64' && -x $producer ]] || exit 2
if [[ -z ${IN_NIX_SHELL:-} ]]; then
    printf -v command_line '%q ' tools/compiler-profile/runtime.sh "$producer" "$out"
    exec nix-shell shell.nix --run "$command_line"
fi
mkdir -p "$out"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
# Neither a shipped fast runtime nor a previous invocation may satisfy this build.
mkdir "$work/root"
ln -s "$PWD/stdlib" "$work/root/stdlib"
ln -s "$PWD/runtime" "$work/root/runtime"
unset ABLA_STATIC_LLVM_LIB ABLA_STATIC_LLD_LIB ABLA_STATIC_ZLIB ABLA_SEED_FAST_RUNTIME
ABLA_SYSROOT="$work/root" ABLA_STDLIB="$PWD/stdlib" ABLA_CACHE_DIR="$work/cache" \
    ABLA_ORC_RUNTIME_BITCODE="$work/runtime.bc" ABLA_DEBUG=0 ABLA_FAST_RUNTIME_OBJECT=1 \
    "$producer" build --fast --offline --no-cache tests/cases/tour/01-hello.ab -o "$work/hello"
[[ -s $work/runtime.bc ]] || { echo 'ORC payload: dynamic compiler did not emit runtime bitcode' >&2; exit 1; }
cp "$work"/cache/fast-runtime-v1/*/host.ab "$work/host.ab"
host=$(ABLA_CACHE_DIR="$work/cache" "$producer" run --fast --offline tools/compiler-profile/hash_host.ab -- "$work/host.ab")
[[ $host =~ ^[0-9a-f]{64}$ && $host == "$(sha256sum "$work/host.ab" | cut -d' ' -f1)" ]] || {
    echo "ORC payload: host digest disagrees with sha256sum" >&2
    exit 1
}
llvm=${ABLA_LLVM_TOOLS:?use the pinned LLVM toolchain}
"$llvm/opt" -passes='globaldce,default<O2>' "$work/runtime.bc" -o "$work/opt.bc"
"$llvm/llc" -O2 -filetype=obj -relocation-model=pic -emulated-tls "$work/opt.bc" -o "$work/runtime.o"
(
    cd "$work"
    object=$(sha256sum runtime.o | cut -d' ' -f1)
    # The static entry alone imports these bytes. No managed string is built at startup.
    {
        echo 'import "../../src/orc_main_static.ab" as compiler'
        echo 'import "../../src/orc_main.ab" as orc'
        echo 'import "../../tools/compiler-profile/host_digest.ab"'
        echo 'import "abla/unsafe/memory/raw"'
        echo 'fun main: int {'
        printf '    orc.bootstrapEmbeddedRuntime(nativeStaticBytes("'
        od -v -An -tx1 runtime.o | tr -d '\n' | sed 's/ /\\x/g'
        printf '"), %s, "%s", "%s", profileHostDigest)\n' "$(wc -c <runtime.o)" "$host" "$object"
        echo '    compiler.main()'
        echo '}'
    } >entry.ab
    sha256sum host.ab entry.ab >manifest
    echo "ORC payload: host=$host object=$object"
)
cp "$work"/{entry.ab,host.ab,manifest} "$out/"

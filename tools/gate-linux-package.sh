#!/usr/bin/env bash
# Offline pre-tag rehearsal. Run inside the release gate's nix-shell and slot.
# --control deletes the private LLVM plugin and must fail before packaging.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "Linux package: $*" >&2; exit 1; }
mode=${1:-}
case $mode in
    --preflight) ;;
    --check|--control) export ABLA_PACKAGE_CPUS=${2:?slot cpus} ABLA_PACKAGE_MEMORY=${ABLA_PACKAGE_MEMORY:-12g} ;;
    *) fail "usage: $0 --preflight | {--check|--control} cpus" ;;
esac
source tools/linux-smoke-images.sh
source tools/llvm-linux-portable-pins.sh
builder=abla-llvm-portable-build
docker image inspect "$builder" >/dev/null || fail "run docker build -f .github/llvm-portable.Dockerfile -t $builder .github"
for image in "$bare_image" "${portability_images[@]}"; do
    docker image inspect "$image" >/dev/null || fail "missing smoke image, run docker pull $image"
done
llvm="$HOME/archive/$LLVM_LINUX_PORTABLE_TAG/$LLVM_LINUX_PORTABLE_NAME.tar.xz"
[[ -s $llvm ]] || fail "install https://github.com/AndreBaltazar8/llvm-project/releases/download/$LLVM_LINUX_PORTABLE_TAG/$LLVM_LINUX_PORTABLE_NAME.tar.xz at $llvm (sha256 $LLVM_LINUX_PORTABLE_SHA256)"

static_env=$(tools/static-llvm-env.sh --offline) || fail "prepare static compiler inputs with tools/static-llvm-env.sh"
mkdir -p build/gate
work=$(mktemp -d "$PWD/build/gate/package.XXXXXXXX")
trap 'chmod -R u+w "$work"; rm -rf -- "$work"' EXIT
mkdir "$work/bin"
need_binaryen() { fail "$*. Run nix-build --no-out-link nix/wasm-opt-static.nix"; }
# Evaluate the output path only. Never realise a missing derivation here.
static=$(nix-instantiate --eval --raw -E '(import ./nix/wasm-opt-static.nix).outPath' || true)
if [[ -n $static && -x $static/bin/wasm-opt ]]; then
    echo "Linux package: wasm-opt from $static"
    cp "$static/bin/wasm-opt" "$work/bin/"
else
    installed=$(printf '%s\n' "$HOME"/.local/share/abla/v[0-9]* | sort -V | tail -1)
    tag=${installed##*/}
    archive=abla-toolchain-dynamic-x86_64-linux.tar.gz
    [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ && -f $installed/$archive ]] ||
        need_binaryen "no installed release archive"
    git diff --quiet "refs/tags/$tag" -- nix/wasm-opt-static.nix nix/nixpkgs.nix ||
        need_binaryen "cannot match Binaryen inputs against $tag"
    echo "Linux package: wasm-opt from $installed/$archive"
    (cd "$installed" && awk -v file="$archive" '$2 == file' SHA256SUMS | sha256sum --check --strict) ||
        need_binaryen "archive checksum failed"
    tar -xOzf "$installed/$archive" abla-toolchain-x86_64-linux/libexec/wasm-opt > "$work/bin/wasm-opt" ||
        need_binaryen "missing wasm-opt in $tag"
    chmod 755 "$work/bin/wasm-opt"
fi
tools/check-wasm-opt-version.sh "$work/bin/wasm-opt" || need_binaryen "wrong wasm-opt"
if [[ $mode == --preflight ]]; then
    echo "$LLVM_LINUX_PORTABLE_SHA256  $llvm" | sha256sum --check --strict
    exit 0
fi

# Stage a minimal checkout. LLVM and patchelf must not expose the host's Nix
# libraries to the packaging script's ldd scans.
mkdir -p "$work"/{home,tmp,elf,abla/tests/cases,abla/build/release}
cp -R stdlib runtime src tools nix LICENSE "$work/abla/"
cp -R tests/cases/llvm-miscompiles "$work/abla/tests/cases/"
cp build/gate/stage2 "$work/abla/build/release/ablac-x86_64-linux"
tool=$(command -v patchelf)
cp -L "$tool" "$work/elf/patchelf"
cp -L "$(patchelf --print-interpreter "$tool")" "$work/elf/loader"
ldd "$tool" | awk '$2 == "=>" && $3 ~ /^\// { print $3 }' |
    while read -r lib; do cp -L "$lib" "$work/elf/"; done
cat > "$work/bin/patchelf" <<'WRAPPER'
#!/bin/sh
exec /work/elf/loader --library-path /work/elf /work/elf/patchelf "$@"
WRAPPER
chmod +x "$work/bin/patchelf"
# shellcheck disable=SC2016
"${smoke_docker[@]}" -v "$work:/work" -v "$llvm:/llvm.tar.xz:ro" \
    -w /work/abla -e HOME=/work/home -e TMPDIR=/work/tmp "$builder" bash -ceu '
    root=$(tools/install-portable-linux-llvm.sh /work /llvm.tar.xz)
    if [[ $1 == --control ]]; then rm "$root/bin/abla-release-plan.so"; fi
    [[ -s $root/bin/abla-release-plan.so ]] || { echo "Linux package: portable LLVM lacks abla-release-plan.so" >&2; exit 1; }
    export ABLA_PORTABLE_LLVM_ROOT="$root" PATH="/work/bin:$root/bin:$PATH" LD_LIBRARY_PATH="$root/lib"
    tools/package-linux-toolchain.sh build/release/ablac-x86_64-linux "$PWD" /work/package.tar.gz
    mkdir /work/install /work/link
    tar -xzf /work/package.tar.gz -C /work/install --strip-components=1
    unset LD_LIBRARY_PATH
    tools/test-external-llvm-fdiv.sh /work/install/bin
    ln -s /work/install/lib/libLLVM.so.23.1 /work/link/libLLVM.so
    ABLA_REQUIRE_PACKAGED_PLANNER=1 LIBRARY_PATH=/work/link tools/test-packaged-release-plan.sh /work/install src/orc_main.ab
' bash "$mode"
tools/test-toolchain-without-c-development.sh "$work/install"
tools/test-linux-toolchain-portability.sh "$work/install"

# Rehearse the default download too. Unlike the dynamic package it has
# in-process lld and no clang driver.
eval "$static_env"
tools/build-static-compiler.sh build/gate/stage2 "$work/ablac-static"
tools/package-linux-static-toolchain.sh "$work/ablac-static" "$PWD" "$work/static.tar.gz"
mkdir "$work/static"
tar -xzf "$work/static.tar.gz" -C "$work/static" --strip-components=1
tools/test-toolchain-without-c-development.sh "$work/static"

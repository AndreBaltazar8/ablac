#!/usr/bin/env bash
# Private to the x86-64 Linux release compiler and its fixpoint builds.
set -euo pipefail
[[ $(uname -sm) == 'Linux x86_64' && $# -gt 0 ]] || exit 2
cd "$(dirname "$0")/.."
name=llvm-23.1.3-compiler-pgo-x86_64-linux
url=https://github.com/AndreBaltazar8/llvm-project/releases/download/llvm-23.1.3-compiler-pgo-1/$name.tar.xz
digest=ab47f42681cfd24fc8dff16428f52ce03444efa3c6fd95adb201ecc1e364bc49
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
fail() { echo "compiler LLVM: $*" >&2; exit 1; }
curl -q --fail --silent --show-error --location --retry 3 --proto '=https' "$url" >"$work/package.tar.xz" ||
    fail "download failed for $url"
printf '%s  %s\n' "$digest" "$work/package.tar.xz" | sha256sum -c - ||
    fail "SHA-256 mismatch for $url"
tar -xJf "$work/package.tar.xz" -C "$work"
exports=$(tools/static-llvm-env.sh "$work/$name")
eval "$exports"
[[ $ABLA_STATIC_LLVM_LIB == "$(realpath "$work/$name")/lib" && -f $ABLA_STATIC_LLVM_LIB/abla-compiler-pgo ]] ||
    fail 'compiler package was not selected'
if [[ -z ${IN_NIX_SHELL:-} ]]; then
    printf -v command_line '%q ' "$@"
    nix-shell shell.nix --run "$command_line"
else
    "$@"
fi

#!/usr/bin/env bash
set -euo pipefail
cc=${1:-build/ablac}
[[ $cc == /* ]] || cc=$PWD/$cc
export ABLA_SYSROOT=$PWD
dir=$(mktemp -d "$PWD/build/cli-hints.XXXXXXXX")
trap 'rm -rf -- "$dir"' EXIT
cd "$dir"
refuse() {
    cat >main.ab
    if "$cc" --emit-llvm main.ab >out 2>err; then echo "accepted $1"; exit 1; fi
    grep -F "$1" err >/dev/null || { cat err; exit 1; }
    [[ $(grep -c '^error' err) == "${2:-1}" ]] || { cat err; exit 1; }
}
for type in Path AnchoredPath; do
    refuse 'Use `readTextResult()`' <<AB
import "abla/fs"
fun read(p: $type): string = p.readText() ?? "default"
fun main {}
AB
done
refuse 'Remove `??`' <<'AB'
class Path { fun readText(): string = "" }
fun main { val v = Path().readText() ?? "default" }
AB

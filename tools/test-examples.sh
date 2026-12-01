#!/usr/bin/env bash
# Every program directly in examples/ (examples/*.ab) builds. A stale import or a renamed name in an example
# otherwise shows only when someone tries it. The examples in subdirectories (android, android-rpc) have their own tests.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
mkdir -p "$project_root/build"
out=$(mktemp -d "$project_root/build/examples-build.XXXXXX")
trap 'rm -rf -- "$out"' EXIT
export ABLA_SYSROOT=$project_root
cd "$project_root"
built=0
failed=0
for source in examples/*.ab; do
    name=$(basename "$source" .ab)
    if "$compiler" build "$source" -o "$out/$name" --fast --no-cache > "$out/$name.log" 2>&1; then
        built=$((built + 1))
    else
        printf 'examples: %s did not build: %s\n' "$source" "$(head -c 400 "$out/$name.log" | tr '\n' ' ')" >&2
        failed=$((failed + 1))
    fi
done
# A glob that matched nothing would pass with no check.
[[ $built -gt 0 ]] || { echo 'examples: no example program found' >&2; exit 1; }
[[ $failed -eq 0 ]] || { echo "examples: $failed of $((built + failed)) did not build" >&2; exit 1; }
echo "examples: all $built programs in examples/ build"

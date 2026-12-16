#!/usr/bin/env bash
# Refuse ambiguous destinations before reading a project or writing its outputs.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
t=$(mktemp -d "$root/build/duplicate-options.XXXXXX")
trap 'rm -rf -- "$t"' EXIT
export ABLA_SYSROOT=$root ABLA_PACKAGE_CACHE=$t/cache ABLA_CACHE_DIR=$t/objects
mkdir "$t/work"
cd "$t/work"
for name in first second; do
    mkdir "$name"
    printf 'name = "%s"\nentry = "main.ab"\n' "$name" > "$name/abla.toml"
    echo 'fun main: int = 0' > "$name/main.ab"
done
cp -R . "$t/before"
reject() {
    local flag=$1 rc=0
    shift
    "$compiler" "$@" > "$t/stdout" 2> "$t/stderr" || rc=$?
    if [[ $rc != 2 || -s $t/stdout || $(cat "$t/stderr") != "error[E_USAGE]: $flag may be specified only once" ]]; then
        echo "expected duplicate $flag error for $* (got $rc)" >&2
        cat "$t/stdout" "$t/stderr" >&2
        exit 1
    fi
}
projects() {
    reject --project "$@" --project first --project second
    reject --project "$@" --project second --project first
    reject --project "$@" --project first --project first
    reject --project "$@" --project first --project ./first
    reject --project "$@" --project first --project missing
    reject --project "$@" --project first --unknown --project missing
    reject --project "$@" --project first --project
}
projects build
for op in update install vendor outdated; do projects package "$op"; done
reject -o build first/main.ab -o one -o two
reject -o build -o two first/main.ab -o one
reject -o build -o one -o one first/main.ab
reject -o build -o one -o ./one first/main.ab
reject -o build -o one --project missing -o two
reject --target build --target x86_64-linux first/main.ab --target wasm32-wasi
reject --target build --target wasm32-wasi --target x86_64-linux first/main.ab
reject --target build first/main.ab --target wasm32-wasi --target wasm32-wasi
reject --target build first/main.ab --target x86_64-windows --target x86_64-windows-hosted
reject --target build --target nowhere --project missing --target x86_64-linux
diff -r "$t/before" .

# The first --target is the output path. The second is the only target
# option. Object emission avoids passing a dash-prefixed path to a linker.
"$compiler" build first/main.ab --fast --emit object -o --target --target wasm32-wasi
[[ -s ./--target ]] || { echo 'missing output named --target' >&2; exit 1; }
echo 'duplicate options: build and package commands reject repeated selections and preserve option operands'

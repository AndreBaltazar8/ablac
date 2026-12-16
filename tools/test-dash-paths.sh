#!/usr/bin/env bash
# File operands starting with '-' must reach external tools as paths.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
t=$(mktemp -d "$root/build/dash-paths.XXXXXX")
trap 'rm -rf -- "$t"' EXIT
export ABLA_SYSROOT=$root
unset ABLA_CACHE_DIR ABLA_TEST_FAST_BUILDS

check() (
    local kind=$1 path output rc
    mkdir "$t/$kind"
    cd "$t/$kind"
    echo 'fun main: int = 41' >main.ab
    if [[ $kind == project || $kind == directory ]]; then mkdir ./--target; fi
    if [[ $kind == project ]]; then
        cp main.ab ./--target/
        printf 'name = "app"\nentry = "main.ab"\n' >./--target/abla.toml
    fi
    # Cold, explicitly relative, then bare again with the same cache.
    for path in --target ./--target --target; do
        output=./--target
        set -- main.ab -o "$path"
        case $kind in
            wasm) set -- "$@" --target wasm32-wasi ;;
            object) set -- "$@" --emit object ;;
            wasm-object) set -- "$@" --target wasm32-wasi --emit object ;;
            static|shared) set -- "$@" --emit "$kind-library" ;;
            project) set -- --project "$path"; output=./--target/build/app ;;
            directory) set -- main.ab -o "$path/app"; output=./--target/app ;;
            cache) set -- main.ab --cache-dir "$path" -o out; output=./out ;;
            absolute) set -- main.ab -o "$PWD/$path" ;;
        esac
        rm -f "$output" "$output.o" "$output.abi.json"
        "$compiler" build "$@" --fast --sidecar
        [[ -s $output && -s $output.o && -s $output.abi.json ]] || {
            echo "$kind: missing output or sidecars for $path" >&2
            exit 1
        }
        case $kind in
            native|project|directory|cache|absolute)
                rc=0
                "$output" || rc=$?
                [[ $rc == 41 ]] || { echo "$kind: $output returned $rc" >&2; exit 1; } ;;
        esac
    done
)
for kind in native wasm object wasm-object static shared project directory cache absolute; do
    check "$kind"
done
echo 'dash paths: output, project and cache operands survive cold and warm builds'

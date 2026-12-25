#!/usr/bin/env bash
# Run Preview 1 commands under an independent WASI host.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/wasm-wasi
mkdir -p "$out"
"$compiler" build tests/cases/wasm-wasi/reader.ab --target wasm32-wasi \
    --no-debug --no-cache -o "$out/reader.wasm"
# Wasmtime's CLI always supplies argv[0]. Node can start with neither
# vector, or with just one, and lets the test inject host failures.
if command -v node >/dev/null; then
    node tests/cases/wasm-wasi/reader.mjs "$out/reader.wasm"
    for profile in release fast; do
        flags=()
        [[ $profile == release ]] || flags+=(--fast)
        "$compiler" build tests/cases/wasm-wasi/startup.ab --target wasm32-wasi \
            --no-debug --no-cache "${flags[@]}" -o "$out/startup-$profile.wasm"
        node --no-warnings tests/cases/wasm-wasi/startup.mjs "$out/startup-$profile.wasm"
    done
    echo 'wasm-wasi: Node startup vectors and host failures passed'
else
    echo 'wasm-wasi: Node startup checks skipped (node not installed)'
fi
runtime=${ABLA_WASMTIME:-wasmtime}
if ! command -v "$runtime" >/dev/null; then
    echo 'wasm-wasi: skipped (wasmtime not installed)'
    exit 0
fi
printf 'one,two\n' > "$out/input.csv"
"$runtime" run --dir "$out::." "$out/reader.wasm"
printf 'input line\n' > "$out/input"
printf 'hello from WASI\n' > "$out/hello.expected"
printf 'return:two words\nfirst:second\n' > "$out/return.expected"
printf 'exit:two words\nfirst:second\n' > "$out/exit.expected"
printf 'input line\n' > "$out/stderr.expected"
printf 'first\nsecond\n' > "$out/files.expected"
printf 'outside the preopen\n' > "$out/outside.txt"
for profile in release fast; do
    flags=()
    [[ $profile == release ]] || flags+=(--fast)
    for program in hello command files; do
        "$compiler" build "tests/cases/wasm-wasi/$program.ab" --target wasm32-wasi \
            --no-debug --no-cache "${flags[@]}" -o "$out/$program-$profile.wasm"
    done
    "$runtime" run "$out/hello-$profile.wasm" > "$out/hello.stdout" 2> "$out/hello.stderr"
    cmp "$out/hello.expected" "$out/hello.stdout"
    [[ ! -s $out/hello.stderr ]] || { cat "$out/hello.stderr" >&2; exit 1; }
    for mode in return exit; do
        arguments=("$mode" 'two words')
        expected=7
        if [[ $mode == exit ]]; then
            arguments+=(extra)
            expected=9
        fi
        actual=0
        "$runtime" run --env ABLA_WASI_FIRST=first --env ABLA_WASI_SECOND=second --env ABLA_WASI_EMPTY= \
            "$out/command-$profile.wasm" "${arguments[@]}" \
            < "$out/input" > "$out/command.stdout" 2> "$out/command.stderr" || actual=$?
        [[ $actual == "$expected" ]] || {
            cat "$out/command.stderr" >&2
            echo "wasm-wasi: $profile $mode exited $actual, expected $expected" >&2
            exit 1
        }
        cmp "$out/$mode.expected" "$out/command.stdout"
        cmp "$out/stderr.expected" "$out/command.stderr"
    done
    rm -rf -- "$out/preopen" "$out/spare"
    mkdir -p "$out/preopen" "$out/spare"
    ln -s ../outside.txt "$out/preopen/escape.txt"
    "$runtime" run "$out/files-$profile.wasm"
    "$runtime" run --dir "$out/spare::x" --dir "$out/preopen::." \
        "$out/files-$profile.wasm" "$PWD/$out/preopen/nested/round-trip.txt" > "$out/files.stdout"
    cmp "$out/files.expected" "$out/files.stdout"
    cmp "$out/files.expected" "$out/preopen/nested/round-trip.txt"
    # The Wasm runtime's collector keeps a checkpoint marker and the allocation table's order (the sweep compacts the
    # table): a reset after a collection frees only what came after the checkpoint (exit 42).
    "$compiler" build tests/cases/modules/runtime-memory-checkpoint-collect.ab --target wasm32-wasi \
        --no-debug --no-cache "${flags[@]}" -o "$out/checkpoint-$profile.wasm"
    actual=0
    "$runtime" run "$out/checkpoint-$profile.wasm" || actual=$?
    [[ $actual == 42 ]] || { echo "wasm-wasi: $profile checkpoint after a collection exited $actual, expected 42" >&2; exit 1; }
    # A rope's flat copy made inside checkpoints younger than the rope moves before them in the table (tests/cases/rope-checkpoint,
    # as tools/test-rope-checkpoint.sh runs it natively): their resets leave it, after collections too.
    "$compiler" build tests/cases/rope-checkpoint/main.ab --target wasm32-wasi \
        --no-debug --no-cache "${flags[@]}" -o "$out/rope-checkpoint-$profile.wasm"
    rope=$("$runtime" run "$out/rope-checkpoint-$profile.wasm" 2>&1) || rope="failed: $rope"
    [[ $rope == 'rope checkpoint ok' ]] || { echo "wasm-wasi: $profile rope checkpoint: $rope" >&2; exit 1; }
done
echo 'wasm-wasi: startup, args, environment, stdio, clocks, randomness, exit paths, preopen-scoped files, a checkpoint across a collection and rope copies before younger checkpoints pass in release and fast builds'

#!/usr/bin/env bash
# The owner cache is active on Linux x86-64 with MADV_WIPEONFORK support.
set -euo pipefail

compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
# The invalid frees below trap on purpose.
ulimit -c 0
if [[ $(uname -s) != Linux || $(uname -m) != x86_64 ]]; then
    echo 'native array cache: Linux x86-64 only'
    exit 0
fi
out="$root/build/native-array-cache"
cases="$root/tests/cases/native-array-cache"
mkdir -p "$out"
# Inspect the header from a test-only runtime helper. The user compiler
# does not expose the array's header address to outside modules.
stdlib="$out/stdlib"
rm -rf "$stdlib"
cp -R "${ABLA_STDLIB:-$root/stdlib}" "$stdlib"
cat "$cases/inspect.ab" >> "$stdlib/abla/runtime/self/entry.ab"
export ABLA_STDLIB="$stdlib"
# The blocks a thread takes one by one from its own banks. By default it takes runs of them instead (test-gc-runs.sh).
export ABLA_GC_RUNS=0

tests=("${@:2}")
if [[ ${#tests[@]} == 0 ]]; then tests=(mark retire lazy stats checkpoint fork freeze relabel grant main ready double-free inside-free); fi

for mode in release fast; do
    flags=()
    [[ $mode == release ]] || flags+=(--fast)
    "$compiler" build "$cases/owner.ab" -o "$out/owner-$mode" --no-cache --stdlib-internals "${flags[@]}"
    for test in "${tests[@]}"; do
        expected=42
        # A trap: an illegal instruction.
        [[ $test != *-free ]] || expected=132
        # With 16-byte headers, and with 32-byte ones.
        for compact in 1 0; do
            status=0
            ABLA_COMPACT_HEADERS=$compact ABLA_MAX_SECONDS=30 tools/run-limited.sh "$out/owner-$mode" "$test" || status=$?
            if [[ $status == 77 ]]; then
                echo "native array cache: no wipe-on-fork marker ($mode)"
                break 2
            fi
            if [[ $status != "$expected" ]]; then
                echo "native array cache: $test ($mode, ABLA_COMPACT_HEADERS=$compact) exited $status" >&2
                exit 1
            fi
        done
        echo "native array cache: $test ($mode) passed"
    done
done

# A program that starts no thread loads thread-blocks-idle.ab in place of thread-blocks.ab (bootstrapNativeGraphStartsThreads):
# `build` says so in the compiler's trace, and the module of `--emit-llvm` (loaded as `run` loads it) has none of its functions.
printf 'import "abla/io"\n// no thread here\nfun main: int { println("hello"); 0 }\n' > "$out/none.ab"
printf 'fun main: int { val worker = thread { 41 }\n    await worker - 41 }\n' > "$out/one.ab"
# Here only a module that the program imports starts one.
printf 'fun workerAnswer(): int { val worker = thread { 41 }\n    await worker }\n' > "$out/worker.ab"
printf 'import "./worker.ab"\nfun main: int = workerAnswer() - 41\n' > "$out/imported.ab"
for program in none one imported; do
    for mode in release fast; do
        flags=(--no-cache)
        [[ $mode == fast ]] && flags+=(--fast)
        ABLA_COMPILER_MEMORY_TRACE=1 "$compiler" build "$out/$program.ab" -o "$out/$program.$mode" "${flags[@]}" \
            > "$out/$program.$mode.trace" 2>&1 || { tail -20 "$out/$program.$mode.trace" >&2; exit 1; }
        "$out/$program.$mode" > /dev/null
        idle=no
        if grep -F frontend.runtime.thread-blocks-idle "$out/$program.$mode.trace" > /dev/null; then idle=yes; fi
        if [[ $idle != $([[ $program == none ]] && echo yes || echo no) ]]; then
            echo "native array cache: $program ($mode): idle blocks: $idle" >&2
            exit 1
        fi
    done
    "$compiler" --emit-llvm "$out/$program.ab" > "$out/$program.ll"
done
if grep -F '"__ablaRuntimeHostCacheRefill"' "$out/none.ll" > /dev/null; then
    echo 'native array cache: --emit-llvm gave a program without threads their blocks' >&2
    exit 1
fi
# What a collection leaves the other threads (the end of thread-blocks.ab) comes with them, wherever the thread is.
for program in one imported; do
    grep -F '__ablaRuntimeHostStwEndPause' "$out/$program.ll" > /dev/null || {
        echo "native array cache: $program has a thread, and its collections leave it no time" >&2
        exit 1
    }
done
if grep -F '__ablaRuntimeHostStwEndPause' "$out/none.ll" > /dev/null; then
    echo 'native array cache: a program without threads got the waits for them' >&2
    exit 1
fi
# The same for waits.ab, which finds threads that wait for each other for ever.
if grep -F '__ablaRuntimeHostWaitRemove' "$out/none.ll" > /dev/null || ! grep -F '__ablaRuntimeHostWaitRemove' "$out/one.ll" > /dev/null; then
    echo 'native array cache: only a program with a thread should load waits.ab' >&2
    exit 1
fi
if ! grep -F '"__ablaRuntimeHostCacheRefill"' "$out/one.ll" > /dev/null; then
    echo 'native array cache: --emit-llvm gave a program with a thread no blocks' >&2
    exit 1
fi
echo 'native array cache: only a program with a thread loads the blocks'

if [[ $# -le 1 ]]; then
    cat "$cases/inspect-memory.ab" >> "$stdlib/abla/runtime/memory/entry.ab"
    cat "$cases/inspect-facade.ab" >> "$stdlib/abla/memory/entry.ab"
    ABLA_FAST_RUNTIME_OBJECT=1 "$compiler" build "$cases/fast.ab" -o "$out/prebuilt" --no-cache --fast
    nm "$out/prebuilt" > "$out/prebuilt.symbols"
    if ! grep -q 'abla_fast_runtime_alloc_state' "$out/prebuilt.symbols"; then
        echo 'native array cache: fast fixture did not link the prebuilt runtime' >&2
        exit 1
    fi
    status=0
    ABLA_MAX_SECONDS=30 tools/run-limited.sh "$out/prebuilt" || status=$?
    case $status in
        42) echo 'native array cache: prebuilt allocation, mark and retirement passed';;
        77) echo 'native array cache: no wipe-on-fork marker (prebuilt)';;
        *) echo "native array cache: prebuilt fixture exited $status" >&2; exit 1;;
    esac
fi

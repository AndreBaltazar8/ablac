#!/usr/bin/env bash
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/wasm-export-extern"
module="$output_directory/wasm-export-extern.wasm"
mkdir -p "$output_directory"

(cd "$project_root" && "$compiler" build \
    tests/cases/wasm-export-extern/build.ab \
    -o "$output_directory/build-driver")
"$output_directory/build-driver"
node "$project_root/tests/cases/wasm-export-extern/run.mjs" "$module"

# A no-entry module needs a callable export, with or without a debug map.
cd "$project_root"
dir=build/wasm-export-extern/empty
mkdir -p "$dir"
echo 'fun quote(n: int): int = n * 125' >"$dir/plain.ab"
cat >"$dir/build.ab" <<'AB'
import "abla/wasm/build"
val built = #wasmBuildModule("plain", "plain.ab", "plain.wasm", fast = true, cache = false)
fun main: int = if (built) 0 else 1
AB
for debug in 1 0; do
    if ABLA_DEBUG=$debug "$compiler" build "$dir/build.ab" --fast -o "$dir/driver" >"$dir/log" 2>&1 ||
        [[ $(grep -c '^error\[E_BUILD_WASM_NO_EXPORT\].*no callable export.*@export' "$dir/log") != 1 ]] ||
        grep -q 'E_DEBUG_INFO' "$dir/log"; then
        cat "$dir/log"
        echo "expected a missing export diagnostic (debug=$debug)"
        exit 1
    fi
done
# Objects are inputs to a later link. A WASI command starts at _start.
"$compiler" build "$dir/plain.ab" --target-triple wasm32-unknown-unknown --object-format wasm --emit object --fast -o "$dir/plain.o"
echo 'fun main {}' >"$dir/start.ab"
"$compiler" build "$dir/start.ab" --target wasm32-wasi --fast -o "$dir/start.wasm"

# A legal export name should not obscure the offending type.
for kind in result array class parameter reflected; do
    case $kind in
        result)
            echo 'import "abla/result"
@export("quote")
fun quote(q: int): Result<int> = Ok(q)' >"$dir/plain.ab"
            want='unsupported result type `Result<int>`' ;;
        array)
            echo '@export("quote")
fun quote(): array<int> = [1]' >"$dir/plain.ab"
            want='unsupported result type `array<int>`' ;;
        class)
            echo 'class Quote(val price: int)
@export("quote")
fun quote(): Quote = Quote(1)' >"$dir/plain.ab"
            want='unsupported result type `Quote`' ;;
        parameter)
            echo '@export("quote")
fun quote(q: array<int>): int = q.size' >"$dir/plain.ab"
            want='unsupported type `array<int>` for parameter `q`' ;;
        reflected)
            echo 'import "abla/build"
fun quote(q: array<int>): int = q.size
#exportFunction("quote", "quote")' >"$dir/plain.ab"
            want='unsupported type `array<int>` for parameter `q`' ;;
    esac
    if "$compiler" build "$dir/build.ab" --fast -o "$dir/driver" >"$dir/log" 2>&1 ||
        ! grep -Fq "$want" "$dir/log" || ! grep -Fq 'help: use a scalar' "$dir/log"; then
        cat "$dir/log"
        echo "expected $want and supported types"
        exit 1
    fi
    grep -F 'plain.ab:' "$dir/log" >/dev/null
done

# Returning strings works on hosted targets. Here the unsupported export
# must point to the right function even with a helper and another export.
cat >"$dir/plain.ab" <<'AB'
fun unrelated(): string = "other"
@export("quantity")
fun quantity(): int = 1
@export("caption")
fun label(): string = "one"
AB
status=0
"$compiler" build "$dir/build.ab" --fast -o "$dir/driver" >"$dir/log" 2>&1 || status=$?
test "$status" = 154
grep -F 'error[E_EXPORT_TARGET_CAPABILITY]: `label` returns `string`' "$dir/log" >/dev/null
grep -F 'plain.ab:4:1' "$dir/log" >/dev/null
grep -F 'set `javascript = true` in `wasmBuildModule`' "$dir/log" >/dev/null
grep -F "target 'wasm32-module' does not support string results" "$dir/log" >/dev/null
grep -F 'use `println` from `abla/io` and supply `abla_host.write`' "$dir/log" >/dev/null

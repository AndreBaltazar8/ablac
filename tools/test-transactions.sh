#!/usr/bin/env bash
# Transactions in the language (`TVar`, `atomic`, `retry`, `orElse`): their
# semantics on one thread under both compile-time evaluators, the bank and
# channel programs under real contention over many runs, and each check's
# diagnostic.
set -euo pipefail

compiler=${1:-build/ablac}
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/transactions"
mkdir -p "$output_directory"
export ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-4096}
export ABLA_MAX_SECONDS=${ABLA_MAX_SECONDS:-300}
export ABLA_MAX_CPU_SECONDS=${ABLA_MAX_CPU_SECONDS:-$ABLA_MAX_SECONDS}
runs=${TRANSACTION_RUNS:-20}

expect_42() {
    set +e
    "$project_root/tools/run-limited.sh" "$@" >"$output_directory/last.out" 2>&1
    local status=$?
    set -e
    if [[ $status -ne 42 ]]; then
        printf 'transactions: %s expected 42, got %s\n' "$1" "$status" >&2
        cat "$output_directory/last.out" >&2
        exit 1
    fi
}

for mode in interp jit; do
    ABLA_COMPILE_EVAL=$mode "$compiler" build \
        "$project_root/tests/cases/modules/transactions.ab" \
        -o "$output_directory/single-$mode" --no-cache
    expect_42 "$output_directory/single-$mode"
done

for program in surface-bank surface-channel nested-orelse; do
    "$compiler" build "$project_root/tests/cases/stm/$program.ab" \
        -o "$output_directory/$program" --no-cache
    run=0
    while [[ $run -lt $runs ]]; do
        ABLA_MAX_SECONDS=60 expect_42 "$output_directory/$program"
        run=$((run + 1))
    done
done
# abla/stm under strict imports: TVar and Transactional unimported, used by
# private declarations, a library's own transactional delegate shared by
# threads; then a program's own TVar, which wins over the library's.
for program in library/main own-tvar; do
    name=${program//\//-}
    "$compiler" build "$project_root/tests/cases/stm/$program.ab" \
        -o "$output_directory/$name" --no-cache
    expect_42 "$output_directory/$name"
done
# The orElse alternatives' kept values survive collections at every point.
ABLA_GC_STRESS=1 expect_42 "$output_directory/nested-orelse"

# One thread in a WebAssembly module (direct transactions, orElse).
if command -v node >/dev/null 2>&1; then wasm_runner=node; else wasm_runner=bun; fi
(cd "$project_root" && "$compiler" build tests/cases/stm/surface-build.ab \
    -o "$output_directory/wasm-driver" --no-cache > "$output_directory/wasm-driver.log" 2>&1) ||
    { cat "$output_directory/wasm-driver.log" >&2; exit 1; }
(cd "$project_root" && "$output_directory/wasm-driver")
wasm_output=$("$wasm_runner" "$project_root/tests/cases/stm/run.mjs" "$output_directory/transactions.wasm")
[[ $wasm_output == 0 ]] || { echo "transactions (WebAssembly): $wasm_output failed" >&2; exit 1; }
# There, an orElse alternative that retries is left by an exception (more in
# tools/test-stm-wasm-unwinding.sh).
(cd "$project_root" && "$compiler" build tests/cases/stm/surface-orelse-wasm-build.ab \
    -o "$output_directory/orelse-driver" --no-cache > "$output_directory/orelse-driver.log" 2>&1) ||
    { cat "$output_directory/orelse-driver.log" >&2; exit 1; }
(cd "$project_root" && "$output_directory/orelse-driver")
wasm_output=$("$wasm_runner" "$project_root/tests/cases/stm/run.mjs" "$output_directory/orelse.wasm")
[[ $wasm_output == 0 ]] || { echo "transactions (WebAssembly orElse): $wasm_output failed" >&2; exit 1; }

fixtures=(
    outside-direct outside-helper outside-lambda outside-retry
    effect-io effect-fs effect-thread effect-delegate effect-native
    resource-tvar resource-local
    mutation-local mutation-object mutation-global
    mutation-alias mutation-alias-loop mutation-alias-assigned mutation-alias-lent mutation-helper mutation-method
    mutation-lambda
    value-array value-field value-generic
    control-return orelse-type reserved outside-transactional
)
diagnostics=(
    'stm.outside-atomic:getValue()' 'stm.outside-atomic:withdraw'
    'stm.outside-atomic:balance' 'stm.outside-atomic:retry'
    'stm.effect:io:println' 'stm.effect:filesystem' 'stm.effect:thread:spawn'
    'stm.effect:io:Loud.getValue' 'stm.effect:native'
    'stm.resource:TVar<Ticket>' 'stm.resource:ticket'
    'stm.outside-mutation:seen' 'stm.outside-mutation:log.append()'
    'stm.outside-mutation:count:calls'
    'stm.outside-mutation:q.takeAt()' 'stm.outside-mutation:box.n' 'stm.outside-mutation:q.append()'
    'stm.outside-mutation:q@' 'stm.outside-mutation:push:queue@99' 'stm.outside-mutation:pool@154'
    'stm.outside-mutation:total@'
    'A TVar cannot hold `array<int>`: another thread could change it' 'its field `x` is a `var`' 'stm.value:array<string>'
    'stm.control:return' 'stm.orElse-type:i64:string'
    'annotation.reserved:__abla_runtime_value' 'stm.outside-atomic:total'
)
index=0
while [[ $index -lt ${#fixtures[@]} ]]; do
    fixture=invalid-stm-${fixtures[$index]}
    expected=${diagnostics[$index]}
    output="$output_directory/$fixture"
    rm -f -- "$output"
    set +e
    "$compiler" build "$project_root/tests/cases/modules/$fixture.ab" \
        -o "$output" --no-cache >"$output.out" 2>"$output.err"
    result=$?
    set -e
    errors=$(grep -c '^error\[' "$output.err" || true)
    if [[ $result -ne 1 ]] || ! grep -Fq "$expected" "$output.err" || [[ $errors -ne 1 ]]; then
        printf 'transactions: %s did not report %s alone\n' "$fixture" "$expected" >&2
        sed -n '1,40p' "$output.err" >&2
        exit 1
    fi
    [[ ! -e $output ]] || exit 1
    index=$((index + 1))
done

printf 'transactions: semantics (both evaluators, WebAssembly), bank, channel and nested orElse under contention (%s runs each), abla/stm under strict imports and a program'"'"'s own TVar, and every check passed\n' "$runs"

#!/usr/bin/env bash
# Delegated class properties (`var balance: int by Box(0)`): the semantics
# program natively, and each misuse with its diagnostic.
set -euo pipefail

compiler=${1:-build/ablac}
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/delegated-properties"
mkdir -p "$output_directory"
export ABLA_MAX_MEMORY_MB=${ABLA_MAX_MEMORY_MB:-4096}
export ABLA_MAX_SECONDS=${ABLA_MAX_SECONDS:-300}
export ABLA_MAX_CPU_SECONDS=${ABLA_MAX_CPU_SECONDS:-$ABLA_MAX_SECONDS}

# A delegated class keeps what it declares besides: its interfaces (an
# upcast, a sealed interface's exhaustive `when is`), and a generic class's
# delegated property in each instance.
for mode in interp jit; do
    ABLA_COMPILE_EVAL=$mode "$compiler" build \
        "$project_root/tests/cases/modules/delegated-properties-conformance.ab" \
        -o "$output_directory/conformance-$mode" --no-cache
    set +e
    "$project_root/tools/run-limited.sh" "$output_directory/conformance-$mode"
    status=$?
    set -e
    if [[ $status -ne 42 ]]; then
        printf 'delegated properties, conformance (%s): expected 42, got %s\n' "$mode" "$status" >&2
        exit 1
    fi
done

for mode in interp jit; do
    ABLA_COMPILE_EVAL=$mode "$compiler" build \
        "$project_root/tests/cases/modules/delegated-properties.ab" \
        -o "$output_directory/program-$mode" --no-cache
    set +e
    "$project_root/tools/run-limited.sh" "$output_directory/program-$mode"
    status=$?
    set -e
    if [[ $status -ne 42 ]]; then
        printf 'delegated properties (%s): expected 42, got %s\n' "$mode" "$status" >&2
        exit 1
    fi
done

fixtures=(
    invalid-delegated-property-getter
    invalid-delegated-property-setter
    invalid-delegated-property-assign-val
    invalid-delegated-property-replace-val
    invalid-delegated-property-replace-type
    invalid-delegated-property-projection
    invalid-delegated-property-argument
    invalid-delegated-property-parameter
    invalid-delegated-property-later
    invalid-delegated-property-self
    invalid-delegated-property-this
    invalid-delegated-extension-field
)
diagnostics=(
    E_DELEGATE_GETTER_MISSING
    E_DELEGATE_SETTER_MISSING
    member.immutable:Holder.value
    E_DELEGATE_REPLACE_VAL
    E_DELEGATE_TYPE_MISMATCH
    E_NOT_DELEGATED
    E_NAMED_ARGUMENT_DELEGATED
    E_PARSE_DELEGATED_PARAMETER
    E_DELEGATE_INITIALIZER_SCOPE
    E_DELEGATE_INITIALIZER_SCOPE
    E_DELEGATE_INITIALIZER_SCOPE
    field.extension-delegate:Point.label
)


index=0
while [[ $index -lt ${#fixtures[@]} ]]; do
    fixture=${fixtures[$index]}
    expected=${diagnostics[$index]}
    output="$output_directory/$fixture"
    rm -f -- "$output"
    set +e
    "$compiler" build \
        "$project_root/tests/cases/modules/$fixture.ab" \
        -o "$output" --no-cache >"$output.out" 2>"$output.err"
    result=$?
    set -e
    # One diagnosis each: the plain code it becomes reports nothing more.
    errors=$(grep -c '^error\[' "$output.err" || true)
    if [[ $result -ne 1 ]] || ! grep -Fq "$expected" "$output.err" || [[ $errors -ne 1 ]]; then
        printf 'delegated properties: %s did not report %s alone\n' \
            "$fixture" "$expected" >&2
        sed -n '1,80p' "$output.err" >&2
        exit 1
    fi
    [[ ! -e $output ]] || exit 1
    index=$((index + 1))
done


# Delegated properties whose types depend on each other (tests/cases/delegated-cycles): each program's first line says what it
# prints, or the diagnostic it is refused with. None may compile with a type that is not its value's.
for source in "$project_root"/tests/cases/delegated-cycles/*.ab; do
    name=$(basename "$source" .ab)
    expectation=$(sed -n '1s|^// ||p' "$source")
    output="$output_directory/cycle-$name"
    rm -f "$output"
    if "$compiler" build "$source" -o "$output" --no-cache > "$output.log" 2>&1; then
        answer=$("$project_root/tools/run-limited.sh" "$output")
        if [[ $expectation != "ok: $answer" ]]; then
            printf 'delegated cycles, %s: printed %s, expected %s\n' "$name" "$answer" "$expectation" >&2
            exit 1
        fi
    elif [[ $expectation != error:* ]] || ! grep -qF -- "${expectation#error: }" "$output.log"; then
        printf 'delegated cycles, %s: expected %s, got:\n' "$name" "$expectation" >&2
        cat "$output.log" >&2
        exit 1
    fi
done

# A delegated local reads through getValue and writes through setValue in every form (tests/cases/modules/
# delegated-local-reads.ab: `.size`, an index, a field, a method, an argument, a template, a loop, a lambda...):
# natively, under `#` in both compile-time tiers, and in a WebAssembly module (tests/cases/delegated-locals). Each
# answers 42, or the number of the first wrong form.
for mode in interp jit; do
    # The program as it is, and its check evaluated under `#` (the same file with `#` before the call).
    sed 's/^fun main: int = delegatedLocalReads()$/fun main: int = #delegatedLocalReads()/' \
        "$project_root/tests/cases/modules/delegated-local-reads.ab" > "$output_directory/compile-time.ab"
    grep -F '#delegatedLocalReads()' "$output_directory/compile-time.ab" > /dev/null
    for program in "$project_root/tests/cases/modules/delegated-local-reads.ab" "$output_directory/compile-time.ab"; do
        name=$(basename "$program" .ab)
        ABLA_COMPILE_EVAL=$mode "$compiler" build "$program" \
            -o "$output_directory/$name-$mode" --no-cache
        set +e
        "$project_root/tools/run-limited.sh" "$output_directory/$name-$mode"
        status=$?
        set -e
        if [[ $status -ne 42 ]]; then
            printf 'delegated locals, %s (%s): form %s is wrong (42 when all are right)\n' "$name" "$mode" "$status" >&2
            exit 1
        fi
    done
done
mkdir -p "$project_root/build/delegated-locals"
rm -f "$project_root/build/delegated-locals/locals.wasm"
wasm_compiler=$compiler
[[ $wasm_compiler == /* ]] || wasm_compiler="$PWD/$wasm_compiler"
(cd "$project_root/tests/cases/delegated-locals" && "$wasm_compiler" build build.ab \
    -o "$output_directory/locals-wasm-build" --no-cache)
"$output_directory/locals-wasm-build"
node --disable-wasm-trap-handler "$project_root/tests/cases/delegated-locals/run.mjs" \
    "$project_root/build/delegated-locals/locals.wasm"
printf '%s\n' \
    'delegated properties: reads, assignments, projection, replacement, construction, resources, compile time and' \
    'diagnostics passed; delegated locals in every form, compile-time tier and WebAssembly'

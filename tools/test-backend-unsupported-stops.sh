#!/usr/bin/env bash
# An instruction the LLVM backend cannot lower (E_LLVM_INSTRUCTION_UNSUPPORTED) stops its function: the instructions after
# it, which may use its missing value, are not lowered (a store of it crashed the compiler). Both build modes.
set -euo pipefail

compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/backend-unsupported-stops"
rm -rf "$output_directory"
mkdir -p "$output_directory"

for mode in "" "--fast"; do
    set +e
    # shellcheck disable=SC2086
    "$compiler" build "$project_root/tests/cases/backend-unsupported-stops/main.ab" $mode --no-cache \
        -o "$output_directory/main" > "$output_directory/out" 2> "$output_directory/err"
    status=$?
    set -e
    if [[ $status -ne 1 ]] ||
        ! grep -F 'error[E_LLVM_INSTRUCTION_UNSUPPORTED]: function `cString` cannot lower' "$output_directory/err" > /dev/null; then
        echo "backend unsupported stops ($mode): expected status 1 and the diagnostic, got $status" >&2
        cat "$output_directory/err" >&2
        exit 1
    fi
    # It names where the instruction came from: the nativeStaticAllocate call on line 7.
    if ! grep -E '^  --> .*backend-unsupported-stops/main\.ab:7:[0-9]+$' "$output_directory/err" > /dev/null; then
        echo "backend unsupported stops ($mode): the diagnostic has no position line" >&2
        cat "$output_directory/err" >&2
        exit 1
    fi
done

# The source fuzzer uses Linux prlimit. Pin the input independently of
# corpus order, then plant the same refusal elsewhere and an extra error.
if [[ $(uname -s) == Linux ]] && command -v prlimit >/dev/null; then
    replay() {
        FUZZ_FIRST=${4:-8} FUZZ_CORPUS="$1" node "$project_root/tools/source-fuzz/fuzz.mjs" \
            "$2" 20803048 1 "$output_directory/$3" >"$output_directory/$3.log"
    }
    fixture=tests/cases/backend-unsupported-stops/main.ab
    replay "$fixture" "$compiler" known
    grep -F '"refused":1' "$output_directory/known.log" >/dev/null
    cp "$project_root/$fixture" "$output_directory/copy.ab"
    cat >"$output_directory/extra.sh" <<'EOF'
#!/usr/bin/env bash
"$REAL_COMPILER" "$@"
echo 'error[E_IR_EMISSION]: planted extra failure' >&2
exit 1
EOF
    chmod +x "$output_directory/extra.sh"
    export REAL_COMPILER="$compiler"
    # Index 28 duplicates whitespace in the signature, outside the comments.
    if replay build/backend-unsupported-stops/copy.ab "$compiler" copy ||
        replay "$fixture" "$compiler" changed 28 ||
        replay "$fixture" "$output_directory/extra.sh" extra; then
        echo "source fuzz: missed an unexpected backend failure" >&2
        exit 1
    fi
    for control in copy changed extra; do
        grep '^internal ' "$output_directory/$control.log" >/dev/null
        grep '^nopos ' "$output_directory/$control.log" >/dev/null
    done
fi
echo "backend unsupported stops: ok"

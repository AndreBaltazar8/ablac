#!/usr/bin/env bash
# An integer literal takes the type of the other operand of an arithmetic or bitwise operator (`b + 1` for a `u8` is a `u8`, wrapping at
# its width), and a `u64` takes a literal that fits: run natively and under `#` they agree with an independent computation
# (tests/cases/modules/integer-literal-operand.ab); a literal that does not fit, and a variable of another narrow type, are still errors.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/integer-literal-operand"
mkdir -p "$output_directory"

"$compiler" build "$project_root/tests/cases/modules/integer-literal-operand.ab" -o "$output_directory/program" --no-cache
set +e
"$output_directory/program"
status=$?
set -e
[[ $status -eq 42 ]] || { echo "integer-literal-operand: exited with $status"; exit 1; }

check_rejected() { # $1 = case, then the texts its diagnostics must contain
    local name=$1 log="$output_directory/$1.err"; shift
    if "$compiler" build "$project_root/tests/cases/integer-literal-operand/$name.ab" -o "$output_directory/invalid" --no-cache > "$log" 2>&1; then
        echo "integer-literal-operand: $name compiled"; exit 1
    fi
    for text in "$@"; do
        grep -qF -- "$text" "$log" || { echo "integer-literal-operand: $name lacks '$text'"; cat "$log"; exit 1; }
    done
}
check_rejected invalid-range 'integer.narrowing:operand@' ':u8:i64'
check_rejected invalid-negative 'integer.narrowing:operand@' ':u8:i64'
check_rejected invalid-variable 'arithmetic.type' ':u8:u16'
check_rejected invalid-u64-range 'integer'
check_rejected invalid-u64-variable 'integer.narrowing:take@' ':u64:i64'
echo "integer-literal-operand: a literal takes its operand's type, natively and under #, as the independent computation says"

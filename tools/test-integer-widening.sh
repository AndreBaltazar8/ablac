#!/usr/bin/env bash
# A narrower integer beside an `int` in arithmetic (`b + n` for a `u8` b) is widened to `int`, and only to `int`: run natively and under `#` it
# agrees with an independent computation (tests/cases/modules/integer-widening.ab); a `u64`, two narrow types and a store into the narrow type
# are still errors.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/integer-widening"
mkdir -p "$output_directory"

"$compiler" build "$project_root/tests/cases/modules/integer-widening.ab" -o "$output_directory/program" --no-cache
set +e
"$output_directory/program"
status=$?
set -e
[[ $status -eq 42 ]] || { echo "integer-widening: exited with $status"; exit 1; }

check_rejected() { # $1 = case, then the texts its diagnostics must contain
    local name=$1 log="$output_directory/$1.err"; shift
    if "$compiler" build "$project_root/tests/cases/integer-widening/$name.ab" -o "$output_directory/invalid" --no-cache > "$log" 2>&1; then
        echo "integer-widening: $name compiled"; exit 1
    fi
    for text in "$@"; do
        grep -qF -- "$text" "$log" || { echo "integer-widening: $name lacks '$text'"; cat "$log"; exit 1; }
    done
}
check_rejected invalid-u64 'arithmetic.type' ':u64:i64'
check_rejected invalid-narrow-pair 'arithmetic.type' ':u8:u16'
check_rejected invalid-store 'integer.narrowing:c@' ':u8:i64'
echo "integer-widening: a narrower integer beside an int is an int, natively and under #, as the independent computation says"

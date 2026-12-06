#!/usr/bin/env bash
# `f64(n)`, `f32(n)`, `int(f)`, `u8(f)` and the other conversions between integers and floats, and between f32 and f64: run natively and
# under `#` they agree with each other and with an independent computation (tests/cases/modules/numeric-conversion.ab); what is no
# conversion is still an error.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/numeric-conversion"
mkdir -p "$output_directory"

"$compiler" build "$project_root/tests/cases/modules/numeric-conversion.ab" -o "$output_directory/program" --no-cache
set +e
"$output_directory/program"
status=$?
set -e
[[ $status -eq 42 ]] || { echo "numeric-conversion: exited with $status"; exit 1; }

check_rejected() { # $1 = case, then the texts its diagnostics must contain
    local name=$1 log="$output_directory/$1.err"; shift
    if "$compiler" build "$project_root/tests/cases/numeric-conversion/$name.ab" -o "$output_directory/invalid" --no-cache > "$log" 2>&1; then
        echo "numeric-conversion: $name compiled"; exit 1
    fi
    for text in "$@"; do
        grep -qF -- "$text" "$log" || { echo "numeric-conversion: $name lacks '$text'"; cat "$log"; exit 1; }
    done
}
check_rejected invalid-text 'type.constructor-argument:f64'
check_rejected invalid-bool 'type.constructor-argument:int'
check_rejected invalid-array 'type.constructor-argument:f32'
echo "numeric-conversion: integers and floats convert, natively and under #, as the independent computation says"

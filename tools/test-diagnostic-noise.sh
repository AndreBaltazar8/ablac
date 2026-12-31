#!/usr/bin/env bash
# One mistake, one diagnostic: an unknown `$name` subparser is named (with an import
# hint), an ambiguous overload isn't also reported as a missing call target, and a
# named-argument error carries its file and adds no code-generation errors.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/diagnostic-noise"
mkdir -p "$output_directory"

check() { # file count expected… (count = number of `error[` lines)
    local file=$1 count=$2; shift 2
    set +e
    diagnostics=$("$compiler" build "$project_root/tests/cases/modules/$file.ab" \
        -o "$output_directory/$file" 2>&1)
    status=$?
    set -e
    [[ $status -ne 0 ]] || { echo "$file: built"; exit 1; }
    local errors; errors=$(grep -c '^error\[' <<<"$diagnostics" || true)
    [[ $errors -eq $count ]] || { echo "$file: $errors errors, expected $count"; echo "$diagnostics"; exit 1; }
    for text in "$@"; do
        [[ $diagnostics == *"$text"* ]] || { echo "$file: missing '$text'"; echo "$diagnostics"; exit 1; }
    done
    if [[ $diagnostics == *E_LLVM_* || $diagnostics == *E_IR_* ]]; then
        echo "$file: code-generation noise"; echo "$diagnostics"; exit 1
    fi
}

check subparser-unknown 1 'No subparser named `$nothing` is available here.' "subparser.unknown:nothing" "abla/json"
check overload-ambiguous-single 1 "call.overload-ambiguous:pick"
check named-argument-required 1 "E_NAMED_ARGUMENT_REQUIRED" "source[named-argument]:$project_root/tests/cases/modules/named-argument-required.ab:"
# `m["a"]` on a Map is one error that names `get`; a fractional index one that names the conversion.
check map-index-read 1 "index.receiver:map:string:i64" 'use `m.get("a")`, which gives `int?`'
check index-float 1 "index.type" 'index must be `int`, but this index is `f64`' '`int(1.5)` drops the fraction'
# The hidden locals of `??` and `?.` are never named, nor their ownership help given.
hidden() { # the last check's diagnostics name no generated local
    local file=$1 name
    for name in __abla_ 'abla index' 'abla destructure' 'hand it on' 'hidden `val`'; do
        [[ $diagnostics != *"$name"* ]] || { echo "$file: names '$name'"; echo "$diagnostics"; exit 1; }
    done
}
check null-default-unknown-call 1 "call.target:parseNumberMissing"
hidden null-default-unknown-call
check safe-call-unknown-receiver 1 "identifier:missingText"
hidden safe-call-unknown-receiver
echo "diagnostic noise: one error per mistake"

# Recovery attaches to the failed operand, in either position. A real
# comparison error in the same function must still be diagnosed.
cat >"$output_directory/deadline.ab" <<'ABLA'
class Job(val timeout: int?)
fun late(job: Job): bool {
    val end = 2 + job.timeout
    val left = end <= 6
    val right = 5 >= end
    val direct = 5 >= (2 + job.timeout)
    5 >= true
}
fun main {}
ABLA
if "$compiler" check "$output_directory/deadline.ab" >"$output_directory/deadline.log" 2>&1; then exit 1; fi
[[ $(grep -c '^error\[' "$output_directory/deadline.log") == 3 ]]
[[ $(grep -c '^detail: arithmetic.type' "$output_directory/deadline.log") == 2 ]]
grep -Fq 'comparison.type:i64:bool' "$output_directory/deadline.log"

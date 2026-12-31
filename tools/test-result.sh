#!/usr/bin/env bash
# abla/result: the cases tests/cases/modules/result.ab runs (a Result through three layers, the bridges, a resource payload; interp/jit/auto rows in
# tests/cases/parity/expected-pass.txt); here a `when` that misses a class is refused, a plain Result refuses a resource payload, and `unwrap` of
# an Err stops the program with the failure's code and message.
set -euo pipefail
compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/result"
mkdir -p "$output_directory"

check_rejected() {
    local fixture=$1
    local expected=$2
    local output="$output_directory/$fixture"
    rm -f "$output"
    local format=()
    if [[ ${3:-} == one ]]; then format=(--diagnostic-format=legacy); fi
    set +e
    "$compiler" "${format[@]}" build "$project_root/tests/cases/result/$fixture.ab" -o "$output" >"$output.out" 2>"$output.err"
    local status=$?
    set -e
    if [[ $status -ne 1 ]] || ! grep -Fq "$expected" "$output.err"; then
        echo "result: $fixture was not rejected with $expected" >&2
        sed -n '1,40p' "$output.err" >&2
        exit 1
    fi
    [[ ! -e $output ]] || exit 1
    # (A refused `?? return` is one error, not the ones it would have led to; a name whose value was refused is unknown after, as for any refused value.)
    # (`strict`: no follow-on at all, as a nullable subject has the type its element would give.)
    if [[ ${3:-} == strict && $(grep -c '^error\[' "$output.err") -ne 1 ]]; then
        echo "result: $fixture gave more than one error" >&2
        sed -n '1,40p' "$output.err" >&2
        exit 1
    fi
    if [[ ${3:-} == one && $(grep '^error\[' "$output.err" | grep -vc '^error\[E_SEMANTIC\]: identifier:') -ne 1 ]]; then
        echo "result: $fixture gave more than one error" >&2
        sed -n '1,40p' "$output.err" >&2
        exit 1
    fi
}

check_rejected invalid-non-exhaustive 'when.non-exhaustive:Result<i64>'
check_rejected invalid-resource-payload 'interface.affine-into-plain:Result<Ticket>:Ok<Ticket>'
check_rejected invalid-propagate-not-result 'result.propagate-type:Result<i64>' one
check_rejected invalid-propagate-default 'result.propagate-type:Result<i64>' one
check_rejected invalid-propagate-resource 'result.propagate-type:ResourceResult<Ticket>' strict
check_rejected invalid-propagate-nullable 'result.propagate-subject:nullable:i64' strict
check_rejected invalid-propagate-fake 'result.propagate-subject:Fake' one
check_rejected invalid-propagate-lambda 'a lambda doesn'\''t count' one
check_rejected invalid-propagate-lambda 'Inside a lambda, handle the `Result` with `when`'
check_rejected invalid-ok-void-missing 'write `ok()` (abla/result)'
check_rejected invalid-ok-empty 'write `ok()` (abla/result)'
check_rejected invalid-ok-user 'supply a value of type'
if grep -Fq "abla/result" "$output_directory/invalid-ok-user.err"; then exit 1; fi

# A step with no value (Result<void>, ok()), isOk/isErr/failureOrNull, withDetail on the way up (tests/cases/modules/result-unit.ab).
output="$output_directory/result-unit"
rm -f "$output"
"$compiler" build "$project_root/tests/cases/modules/result-unit.ab" -o "$output"
set +e
actual=$("$project_root/tools/run-limited.sh" "$output")
status=$?
set -e
if [[ $status -ne 42 || $actual != $'ok 5 send.negative (connect: host b) true false false true true true true check.zero 8\nunit ok\n502 tls.verify host db1 0 true' ]]; then
    echo "result: result-unit expected 42 and its lines, got $status" >&2
    echo "$actual" >&2
    exit 1
fi

# A program's own extension on a Result instance is the more specific one (tests/cases/result/own-extension.ab).
output="$output_directory/own-extension"
rm -f "$output"
"$compiler" build "$project_root/tests/cases/result/own-extension.ab" -o "$output"
set +e
actual=$("$project_root/tools/run-limited.sh" "$output")
status=$?
set -e
if [[ $status -ne 42 || $actual != "true false true" ]]; then
    echo "result: own-extension expected 42 and its line, got $status" >&2
    echo "$actual" >&2
    exit 1
fi

output="$output_directory/unwrap-panic"
rm -f "$output"
"$compiler" build "$project_root/tests/cases/result/unwrap-panic.ab" -o "$output"
set +e
"$output" >"$output.out" 2>"$output.err"
status=$?
set -e
if [[ $status -ne 101 ]] || ! grep -Fq 'panic: unwrap of an Err: disk.full: no space left' "$output.err"; then
    echo "result: unwrap of an Err expected exit 101 with the failure named, got $status" >&2
    sed -n '1,10p' "$output.err" >&2
    exit 1
fi

# The cause chain: each failure under the first, at most 8 (tests/cases/result/unwrap-panic-chain.ab).
output="$output_directory/unwrap-panic-chain"
rm -f "$output"
"$compiler" build "$project_root/tests/cases/result/unwrap-panic-chain.ab" -o "$output"
set +e
"$output" >"$output.out" 2>"$output.err"
status=$?
set -e
if [[ $status -ne 101 ]] || ! grep -Fq 'panic: unwrap of an Err: level.9: failed at 9 (status 503); caused by level.8: failed at 8; caused by level.7: failed at 7; caused by level.6: failed at 6; caused by level.5: failed at 5; caused by level.4: failed at 4; caused by level.3: failed at 3; caused by level.2: failed at 2; caused by level.1: failed at 1; caused by ...' "$output.err"; then
    echo "result: unwrap of an Err with causes expected exit 101 with the chain named, got $status" >&2
    sed -n '1,10p' "$output.err" >&2
    exit 1
fi

# The success local in a Result propagation block is no longer nullable at
# its tail. A lost type made array.size lower as a class field access.
for mode in fast release; do
    flags=()
    if [[ $mode == fast ]]; then flags=(--fast); fi
    output="$output_directory/propagate-fields-$mode"
    "$compiler" build "$project_root/tests/cases/result/propagate-fields.ab" -o "$output" "${flags[@]}"
    "$output" || { echo "result: propagated fields ($mode) failed with $?" >&2; exit 1; }
done

# unwrap of a reference value (array, nullable array, class): the Err arm's panic gives no value (tests/cases/result/unwrap-reference.ab).
output="$output_directory/unwrap-reference"
rm -f "$output"
"$compiler" build "$project_root/tests/cases/result/unwrap-reference.ab" -o "$output"
set +e
"$output"
status=$?
set -e
if [[ $status -ne 42 ]]; then
    echo "result: unwrap of a reference value expected 42, got $status" >&2
    exit 1
fi

# valueOrNull of a Result whose value may be null already: `T?` is then `T` (tests/cases/result/value-or-null-nullable.ab).
output="$output_directory/value-or-null-nullable"
rm -f "$output"
"$compiler" build "$project_root/tests/cases/result/value-or-null-nullable.ab" -o "$output"
"$output" || { echo "result: valueOrNull of a nullable value failed with $?" >&2; exit 1; }

output="$output_directory/unwrap-panic-detail"
rm -f "$output"
"$compiler" build "$project_root/tests/cases/result/unwrap-panic-detail.ab" -o "$output"
set +e
"$output" >"$output.out" 2>"$output.err"
status=$?
set -e
if [[ $status -ne 101 ]] || ! grep -Fq 'panic: unwrap of an Err: port.range: a port is 1 to 65535: 70000' "$output.err"; then
    echo "result: unwrap of an Err with a detail expected exit 101 with the detail named, got $status" >&2
    sed -n '1,10p' "$output.err" >&2
    exit 1
fi

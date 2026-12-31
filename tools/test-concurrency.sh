#!/usr/bin/env bash
set -euo pipefail

compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/concurrency"
mkdir -p "$output_directory"

"$compiler" build \
    "$project_root/tests/cases/modules/concurrency.ab" \
    -o "$output_directory/program"
set +e
"$project_root/tools/run-limited.sh" "$output_directory/program"
status=$?
set -e
if [[ $status -ne 42 ]]; then
    echo "concurrency: LLVM program expected 42, got $status" >&2
    exit 1
fi

"$compiler" build \
    "$project_root/tests/cases/modules/thread-heap-mutex.ab" \
    -o "$output_directory/thread-heap-mutex"
set +e
"$project_root/tools/run-limited.sh" "$output_directory/thread-heap-mutex"
status=$?
set -e
if [[ $status -ne 42 ]]; then
    echo "concurrency: mutex slots must hold the platform pthread_mutex_t (expected 42, got $status)" >&2
    exit 1
fi

"$compiler" build \
    "$project_root/tests/cases/concurrency/thread-rope-flatten.ab" \
    -o "$output_directory/thread-rope-flatten"
set +e
"$project_root/tools/run-limited.sh" "$output_directory/thread-rope-flatten"
status=$?
set -e
if [[ $status -ne 42 ]]; then
    echo "concurrency: readers must not see a rope's children cleared by a concurrent flatten (expected 42, got $status)" >&2
    exit 1
fi

# A thread reads the vals around it: optimized, --fast, ablac run, and at compile time (the program compares that answer).
plain=tests/cases/concurrency/thread-plain-capture
for mode in "" --fast; do
    "$compiler" build "$project_root/$plain.ab" -o "$output_directory/thread-plain-capture" $mode
    "$project_root/tools/run-limited.sh" "$output_directory/thread-plain-capture" >"$output_directory/plain.out"
    cmp "$project_root/$plain.txt" "$output_directory/plain.out"
done
"$compiler" run "$project_root/$plain.ab" >"$output_directory/plain.out"
cmp "$project_root/$plain.txt" "$output_directory/plain.out"

rm -f "$output_directory/invalid"
set +e
"$compiler" build \
    "$project_root/tests/cases/bootstrap/invalid-concurrency.ab" \
    -o "$output_directory/invalid" \
    >"$output_directory/invalid.out" \
    2>"$output_directory/invalid.err"
invalid_status=$?
set -e
if [[ $invalid_status -ne 1 ]]; then
    echo "concurrency: invalid program was accepted" >&2
    exit 1
fi
diagnostics=(
    'yield.outside-generator'
    'await.type:i64'
    'generator.empty'
    'yield.affine:shared:Ticket'
    'task.affine-result:Ticket'
    'thread.capture-type:value:i64'
    'thread.capture-mutation'
    'thread.mutable-global'
)
for diagnostic in "${diagnostics[@]}"; do
    grep -Fq "$diagnostic" "$output_directory/invalid.err"
done
grep -Fq 'A thread cannot use `value` directly, because a `var` can still be assigned to.' "$output_directory/invalid.err"
grep -Fq 'note: `value` is captured here' "$output_directory/invalid.err"
grep -Fq 'Copy `value` before starting the thread with `val valueCopy = value`, then use `valueCopy` in the thread.' "$output_directory/invalid.err"
[[ ! -e $output_directory/invalid ]] || exit 1

# Both suggestions must work together, even with the first choice taken.
cat >"$output_directory/captures.ab" <<'AB'
fun launch(port: int, tries: int): int {
    val portCopy = 1
    val job = thread { port + tries + portCopy }
    await job
}
fun main: int = launch(1, 2) - 4
AB
if "$compiler" check "$output_directory/captures.ab" 2>"$output_directory/captures.err"; then
    echo 'concurrency: two direct parameter captures accepted' >&2
    exit 1
fi
grep -Fq 'Copy `port` before starting the thread with `val portCopy2 = port`, then use `portCopy2` in the thread.' "$output_directory/captures.err"
grep -Fq 'Copy `tries` before starting the thread with `val triesCopy = tries`, then use `triesCopy` in the thread.' "$output_directory/captures.err"
sed 's/val job = thread { port + tries/val portCopy2 = port; val triesCopy = tries; val job = thread { portCopy2 + triesCopy/' \
    "$output_directory/captures.ab" >"$output_directory/copied.ab"
"$compiler" check "$output_directory/copied.ab"

defer_fixtures=(invalid-defer-result invalid-defer-control)
defer_diagnostics=(defer.result defer.control)
for index in "${!defer_fixtures[@]}"; do
    fixture=${defer_fixtures[$index]}
    rm -f "$output_directory/$fixture"
    set +e
    "$compiler" build \
        "$project_root/tests/cases/bootstrap/$fixture.ab" \
        -o "$output_directory/$fixture" \
        >"$output_directory/$fixture.out" \
        2>"$output_directory/$fixture.err"
    fixture_status=$?
    set -e
    if [[ $fixture_status -ne 1 ]]; then
        echo "concurrency: $fixture was accepted" >&2
        exit 1
    fi
    grep -Fq "${defer_diagnostics[$index]}" \
        "$output_directory/$fixture.err"
    [[ ! -e $output_directory/$fixture ]] || exit 1
done

echo 'concurrency: defer/generator/task/thread LLVM/diagnostic checks and concurrent rope flattening passed'

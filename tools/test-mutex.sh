#!/usr/bin/env bash
set -euo pipefail

compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/mutex"
source_file="$project_root/tests/cases/modules/mutex.ab"
mkdir -p "$output_directory"

"$compiler" --emit-llvm "$source_file" > "$output_directory/program.ll"
opt -passes=verify -disable-output "$output_directory/program.ll"
"$compiler" build "$source_file" -o "$output_directory/program"
set +e
"$project_root/tools/run-limited.sh" "$output_directory/program"
status=$?
set -e
if [[ $status -ne 42 ]]; then
    echo "mutex: LLVM expected 42, got $status" >&2
    exit 1
fi

fixtures=(invalid-mutex-callback-mode invalid-mutex-lambda-callback-type invalid-mutex-element)
diagnostics=('mutex.with.callback-mode' 'mutex.with.callback-type' 'mutex.element-affine:Counter')
index=0
while [[ $index -lt ${#fixtures[@]} ]]; do
    output="$output_directory/${fixtures[$index]}"
    rm -f "$output"
    set +e
    "$compiler" build \
        "$project_root/tests/cases/bootstrap/${fixtures[$index]}.ab" \
        -o "$output" >"$output.out" 2>"$output.err"
    fixture_status=$?
    set -e
    if [[ $fixture_status -ne 1 ]] ||
        ! grep -Fq "${diagnostics[$index]}" "$output.err"; then
        echo "mutex: ${fixtures[$index]} diagnostic mismatch" >&2
        sed -n '1,80p' "$output.err" >&2
        exit 1
    fi
    [[ ! -e $output ]] || exit 1
    index=$((index + 1))
done

cat > "$output_directory/filename.ab" <<'ABLA'
resource class Jobs(val names: array<string>)
fun take(var jobs: Jobs): string = jobs.names[0]
fun main {
    val jobs = Mutex(Jobs(["one"]))
    val name = jobs.with(take)
}
ABLA
if "$compiler" build "$output_directory/filename.ab" -o "$output_directory/filename" > "$output_directory/filename.log" 2>&1; then
    echo "mutex: a callback returning a filename was accepted" >&2
    exit 1
fi
grep -Fq 'error[E_SEMANTIC]: mutex.with.result:string' "$output_directory/filename.log"
grep -Fq 'Return a scalar such as a job index and do I/O after `with` releases the lock' "$output_directory/filename.log"


# A method a handle does not have names the ones it has.
cat > "$output_directory/members.ab" <<'AB'
resource class Counter(var value: int)
fun main {
    val state = Mutex(Counter(0))
    state.withLock { var c -> c.value }
    state.with()
    val owner = Shared(Counter(1))
    owner.borrow()
    val seen = owner.downgrade()
    seen.lock()
    val hits = Cell(1)
    hits.update(2)
}
AB
if "$compiler" --emit-llvm "$output_directory/members.ab" > /dev/null 2> "$output_directory/members.log"; then exit 1; fi
for line in '`Mutex<Counter>` has no method called `withLock`.' '`Mutex.with` takes one function' \
    '`Shared<Counter>` has no method called `borrow`.' '`Weak<Counter>` has no method called `lock`.' \
    '`Cell<int>` has no method called `update`.' 'Use `.with { var value -> … }`' 'Read it with `.get()`'; do
    grep -Fq "$line" "$output_directory/members.log" || { cat "$output_directory/members.log" >&2; exit 1; }
done

echo 'mutex: synchronized clone/with + staging + LLVM passed'

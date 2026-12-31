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

cat > "$output_directory/view.ab" <<'ABLA'
class Job(var id: int)
resource class Jobs(val all: array<Job>)
fun first(var jobs: Jobs): Job = jobs.all[0]
fun main {
    val jobs = Mutex(Jobs([Job(1)]))
    val job = jobs.with(first)
}
ABLA
if "$compiler" build "$output_directory/view.ab" -o "$output_directory/view" > "$output_directory/view.log" 2>&1; then
    echo "mutex: a callback returning a view of the value was accepted" >&2
    exit 1
fi
grep -Fq 'detail: mutex.with.result:borrow:Job' "$output_directory/view.log"
grep -Fq 'Return a new value or a copy, or take the value out with `takeAt` or `take`' "$output_directory/view.log"


# Nor can it return what someone outside the lock still holds, or an element a loop is at: only what comes from the value is followed.
# A local of the callback with the same name (`j`, or its parameter's `q`) is another one wherever its own scope does not reach.
index=0
for body in 'j' 'for (each in q.all) if (each.id == 1) return each; Job(0)' \
    'if (q.all.size > 5) { val j = Job(3); j.id = 4 }; j' \
    'if (q.all.size > 5) { val j = Job(3); return j }; j' \
    'if (q.all.size > 5) { val (j, n) = Pair(Job(3), 2); j.id = n }; j' \
    'if (q.all.size > 5) return j; val j = Job(3); j' \
    'val r = if (q.all.size > 5) { val j = Job(3); j } else j; r' \
    'val f = { -> val j = Job(3); j.id }; if (f() > 7) Job(4) else j' \
    'val f = { j: int -> j + 1 }; if (f(1) > 7) Job(4) else j' \
    'for (j in 0 until 3) if (j > 9) return Job(4); j' \
    'if (q.all.size > 5) { val q = Jobs([Job(3)]); return q.all[0] }; q.all[0]'; do
    index=$((index + 1))
    cat > "$output_directory/outside-$index.ab" <<ABLA
import "abla/tuple"
class Job(var id: int)
resource class Jobs(val all: array<Job>)
fun go(jobs: Mutex<Jobs>, j: Job): void {
    val got = jobs.with { var q -> $body }
    got.id = 2
}
fun main { go(Mutex(Jobs([Job(1)])), Job(2)) }
ABLA
    if "$compiler" check "$output_directory/outside-$index.ab" > "$output_directory/outside-$index.log" 2>&1; then
        echo "mutex: a callback returning a value held elsewhere was accepted: $body" >&2
        exit 1
    fi
    grep -Fq 'This `Mutex.with` callback returns a value that someone else still holds.' "$output_directory/outside-$index.log"
    grep -Fq 'help: Return a new value or a copy, or take it out of the `Mutex` with' "$output_directory/outside-$index.log"
done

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

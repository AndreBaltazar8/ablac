#!/usr/bin/env bash
set -euo pipefail

compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/nullable-refinement"
mkdir -p "$output_directory"

"$compiler" build \
    "$project_root/tests/cases/modules/nullable-refinement.ab" \
    -o "$output_directory/program"
set +e
"$project_root/tools/run-limited.sh" "$output_directory/program"
native_status=$?
set -e
if [[ $native_status -ne 42 ]]; then
    echo "nullable refinement: LLVM expected 42, got $native_status" >&2
    exit 1
fi

fixtures=(
    invalid-nullable-mutable-refinement
    invalid-nullable-field-refinement
    invalid-nullable-refinement-escape
)

for fixture in "${fixtures[@]}"; do
    output="$output_directory/$fixture"
    rm -f "$output"
    set +e
    "$compiler" build \
        "$project_root/tests/cases/bootstrap/$fixture.ab" \
        -o "$output" >"$output.out" 2>"$output.err"
    status=$?
    set -e
    if [[ $status -ne 1 ]] ||
        ! grep -Fq 'member:nullable:' "$output.err"; then
        echo "nullable refinement: $fixture was not rejected" >&2
        sed -n '1,80p' "$output.err" >&2
        exit 1
    fi
    [[ ! -e $output ]] || exit 1
done
# The same checked path, in the arm where the test says it isn't null.
nullable_help() {
    local name=$1 body=$2 want=$3 status=0
    local source="$output_directory/$name.ab" log="$output_directory/$name.log"
    cat >"$source" <<'AB'
class Row(val name: string) { fun read(): string = this.name }
class Holder(var row: Row?, var fn: ((int) -> int)? = null)
var current: Row? = null
var handler: ((int) -> int)? = null
fun consume(row: Row): string = row.name
fun main {
    var r: Row? = Row("local")
    val box = Holder(r)
    var xs: array<int>? = [1]
    var f: ((int) -> int)? = null
AB
    printf '    %s\n}\n' "$body" >>"$source"
    "$compiler" check "$source" >"$log" 2>&1 || status=$?
    if [[ $status != 1 ]] || ! grep -Fq "$want" "$log" ||
        [[ $(grep -c '^help:' "$log") != 1 ]]; then
        echo "nullable refinement: $name expected $want" >&2
        cat "$log" >&2
        exit 1
    fi
}

copy='Copy it first: `val snapshot = r`, then check `snapshot`.'
nullable_help read 'if (r != null) { r = null; r.name }' "$copy"
nullable_help method 'if (null == r) { return } else { r = null; r.read() }' "$copy"
nullable_help loop 'while (r != null) { r = null; consume(r) }' "$copy"
nullable_help index 'if (xs != null) { xs = null; xs[0] }' 'val snapshot = xs'
nullable_help textindex 'var text: string? = "abc"; if (text != null) { text = null; text[0] }' 'val snapshot = text'
nullable_help field 'if (box.row != null) box.row.name' 'A field can change after the check. Copy it first: `val snapshot = box.row`'
nullable_help global 'if (current != null) current.name' 'val snapshot = current'
nullable_help callback 'if (f != null) { f = null; f(1) }' 'val snapshot = f'
nullable_help fieldcall 'if (box.fn != null) box.fn(1)' 'val snapshot = box.fn'
nullable_help globalcall 'if (handler != null) handler(1)' 'val snapshot = handler'
nullable_help shadow 'if (r != null) { var r: Row? = null; r.name }' 'check it for null first'
nullable_help opposite 'if (r == null) r.name' 'check it for null first'
nullable_help other 'if (box.row != null) r.name' 'check it for null first'


# One program exercises the same reads through the interpreter, JIT, live
# lowerer and both native builds. In particular a nullable overload remains
# preferred, also on the inferred copy, while a required Row works too.
source_file="$output_directory/flow.ab"
cat >"$source_file" <<'AB'
import "abla/io"
import "abla/process"
class Node(val value: int, val next: Node? = null)
class Row(var id: int)
fun show(x: Row?): int = 1
fun show(x: Row): int = 2
fun required(x: Row): int = x.id
fun <T> keep(x: T): T = x
fun read(var r: Row?): int {
    while (r != null) return r.id
    return 0
}
fun total(start: Node?): int {
    var current = start
    var sum = 0
    while (current != null) {
        sum += current.value
        current = current.next
    }
    sum
}
fun paths(start: Node?): int {
    var r = start
    val left = if (!(null == r) && r.value > 0) r.value else 0
    val right = if (r == null || r.value == 0) 0 else r.value
    val arm = when (r) { null -> 0; else -> r.value }
    val item = r ?? return 0
    left + right + arm + r.value + item.value
}
fun loop(start: Node?): int {
    var r = start
    var sum = 0
    while (true) {
        if (r == null) break
        sum += r.value
        r = r.next
        if (r == null) continue
        sum += r.value
        r = r.next
    }
    sum
}
fun store(x: int?): int {
    var n = x
    if (n == null) n = 20
    n = n + 1
    n + 1
}
fun checked(x: Node?): int {
    var r = x
    if (r == null) panic("expected a row")
    r.value
}
fun choice(): int {
    var r: Row? = Row(20)
    if (r == null) return 0
    val row = r
    val kept = keep(r)
    if (kept == null) return 0
    val first = show(r)
    first + show(row) + required(row) + row.id
}
fun inferred(start: Node?): int {
    var r = start
    if (r == null) return 0
    val copy = if (true) r else Node(2)
    val deferred = { r }
    val inside = {
        var t = start
        t = Node(40)
        t.value
    }
    inside() + selected(copy) + selected(deferred())
}
fun selected(x: Node?): int = 1
fun selected(x: Node): int = 2
fun plus(x: Node): int = x.value
fun visits(start: Node?): int {
    var r = start
    if (r == null) return 0
    var n = 0
    while (n < 42) { n += plus(r) }
    n
}
fun callback(f: ((int) -> int)?): int {
    var g = f
    var xs: array<int>? = [41]
    if (g != null && xs != null) g(xs[0]) else 0
}
fun compare(x: string?, y: string): bool {
    var s = x
    if (s == null) s = y
    s == y
}
fun main {
    val a = Node(20, Node(22))
    var row: Row? = Row(20)
    println(total(a))
    println(#total(Node(20, Node(22))))
    println(paths(a))
    println(loop(a))
    println(store(null))
    println(choice())
    println(checked(Node(20)))
    println(read(row))
    println(callback({ i: int -> i + 1 }))
    println(inferred(a))
    println(visits(Node(21)))
    println(compare(null, "same"))
}
AB
expected='42
42
100
42
22
42
20
20
42
42
42
true'
check_output() {
    local got
    got=$("$@") || { echo "nullable flow: failed $*" >&2; exit 1; }
    [[ "$got" == "$expected" ]] || { echo "nullable flow: $* gave $got" >&2; exit 1; }
}
"$compiler" check "$source_file"
for mode in interp jit auto; do
    ABLA_COMPILE_EVAL=$mode ABLA_JIT_CACHE=0 check_output "$compiler" run --no-live "$source_file"
done
for mode in --fast ''; do
    "$compiler" build $mode --no-cache "$source_file" -o "$output_directory/flow"
    check_output "$output_directory/flow"
done

if [[ $(uname -s) == Linux && $(uname -m) == x86_64 ]]; then
    live="$output_directory/live.ab"
    cat >"$live" <<'AB'
import "abla/io"
import "abla/process"
import "abla/live"
import "abla/sys/linux/fs"
import "abla/sys/linux/process"
import "abla/text"
class Row(val id: int)
fun value(start: Row?): int {
    var r = start
    if (r != null) return r.id + 1
    return 0
}
fun main {
    val path = Path(linuxArgument(linuxArgumentCount() - 1))
    println(value(Row(40)))
    if (!path.writeText(path.readText().replace("r.id + " + "1", "r.id + 2"))) panic("edit failed")
    val change = liveReload()
    if (!change.applied()) panic(change.message)
    println(value(Row(40)))
}
AB
    got=$(ABLA_JIT_CACHE=0 "$compiler" run --live "$live" -- "$live")
    [[ $got == $'41\n42' ]] || { echo "unexpected live reload: $got" >&2; exit 1; }
fi

# An invalidating path is enough. Each check must reject the read itself.
bad_read() {
    local name=$1 body=$2 want=$3 status=0
    local source="$output_directory/$name.ab" log="$output_directory/$name.log"
    cat >"$source" <<'AB'
class Item(var id: int)
fun edit(var item: Item) { item.id += 1 }
fun maybe(): Item? = Item(1)
fun use(n: int) {}
resource class Handle(val id: int) { fun drop(): void {} }
fun main {
    var r = maybe()
AB
    printf '    %s\n}\n' "$body" >>"$source"
    "$compiler" check "$source" >"$log" 2>&1 || status=$?
    if [[ $status != 1 ]] || ! grep -Fq "$want" "$log"; then
        echo "nullable flow: $name should reject $want" >&2
        cat "$log" >&2
        exit 1
    fi
}
bad='member:nullable:Item.id'
bad_read join 'if (r != null) { if (r.id == 1) r = null; use(r.id) }' "$bad"
bad_read back 'if (r != null) { while (true) { use(r.id); r = null; continue } }' "$bad"
bad_read test 'if (r == null) return; while (r.id > 0) { r = null }' "$bad"
bad_read escape 'while (r != null) { break }; use(r.id)' "$bad"
bad_read loan 'if (r != null) { edit(r); use(r.id) }' "$bad"
bad_read moved 'if (r != null) { val held = move(r); use(r.id) }' "$bad"
bad_read callbackWrite 'val write = { r = null }; if (r != null) { write(); use(r.id) }' "$bad"
bad_read later 'if (r != null) { val f = { r.id }; r = null; use(f()) }' "$bad"
bad_read alternative 'val x = r ?? Item(2); use(r.id)' "$bad"
bad_read unknown 'if (r != null) { r = maybe(); use(r.id) }' "$bad"
bad_read condition 'if (r != null && if (true) { r = null; true } else false) use(r.id)' "$bad"
bad_read inside 'while (r != null) { r = null; use(r.id) }' "$bad"
bad_read arm 'when (r) { null -> 0; else -> { r = null; r.id } }' "$bad"
bad_read affine 'var s: Handle? = null; if (s != null) s.id' 'member:nullable:'
bad_read gen 'val g = generator { r = null; yield 1 }; if (r != null) use(r.id)' "$bad"
bad_read worker 'val t = thread { r = null; 0 }; if (r != null) use(r.id); use(await t)' "$bad"
grep -Fq 'A closure can change `r`' "$output_directory/callbackWrite.log" || exit 1
grep -Fq 'An assignment or mutable use' "$output_directory/loan.log" || exit 1
bad_read increment 'var n: int? = 0; if (n != null) { n++; use(n) }' 'There is no postfix `++`'
bad_read decrement 'var n: int? = 0; if (n != null) { n--; use(n) }' 'There is no postfix `--`'

# The hover on the guard and on the target of an assignment remains nullable.
cat >"$output_directory/hover.ab" <<'AB'
class Row(val id: int)
fun test(start: Row?): int {
    var r = start
    if (r != null) {
        val n = r.id
        r = null
        return n
    }
    return 0
}
fun main {}
AB
printf '%s\n' \
    '{"schema":1,"id":1,"method":"initialize","params":{"workspaceRoots":[],"clientName":"display","clientVersion":"1","analysisMode":"graph-v2"}}' \
    "{\"schema\":1,\"id\":2,\"method\":\"analyze\",\"params\":{\"roots\":[\"$output_directory/hover.ab\"],\"fields\":[\"diagnostics\",\"occurrences\"]}}" |
    "$compiler" analyze --stdio > "$output_directory/hover.jsonl"
node - "$output_directory/hover.jsonl" <<'JS'
const assert = require('node:assert/strict')
const replies = require('node:fs').readFileSync(process.argv[2], 'utf8').trim().split('\n').map(JSON.parse)
const doc = replies[1].result.documents.find(d => d.uri.endsWith('/hover.ab'))
assert.deepEqual(doc.diagnostics, [])
assert.deepEqual(doc.occurrences.filter(o => o.name === 'r').map(o => o.type), ['Row?', 'Row?', 'Row', 'Row?'])
JS

echo "nullable refinement: stable locals/parameters + branch polarity + compile-time/LLVM passed"

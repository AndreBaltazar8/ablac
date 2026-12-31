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
nullable_help read 'if (r != null) r.name' "$copy"
nullable_help method 'if (null == r) { return } else r.read()' "$copy"
nullable_help loop 'while (r != null) consume(r)' "$copy"
nullable_help index 'if (xs != null) xs[0]' 'val snapshot = xs'
nullable_help textindex 'var text: string? = "abc"; if (text != null) text[0]' 'val snapshot = text'
nullable_help field 'if (box.row != null) box.row.name' 'A field can change after the check. Copy it first: `val snapshot = box.row`'
nullable_help global 'if (current != null) current.name' 'val snapshot = current'
nullable_help callback 'if (f != null) f(1)' 'val snapshot = f'
nullable_help fieldcall 'if (box.fn != null) box.fn(1)' 'val snapshot = box.fn'
nullable_help globalcall 'if (handler != null) handler(1)' 'val snapshot = handler'
nullable_help shadow 'if (r != null) { var r: Row? = null; r.name }' 'check it for null first'
nullable_help opposite 'if (r == null) r.name' 'check it for null first'
nullable_help other 'if (box.row != null) r.name' 'check it for null first'


echo "nullable refinement: stable locals/parameters + branch polarity + compile-time/LLVM passed"

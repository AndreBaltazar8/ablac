#!/usr/bin/env bash
set -euo pipefail
# An error in a module whose names are rewritten (imported under an alias)
# reports its position in the module's file, not in the rewritten text.

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
case_directory=tests/cases/rewritten-diagnostics
output_directory="$project_root/build/rewritten-diagnostics"
mkdir -p "$output_directory"

if (cd "$project_root" && "$compiler" build "$case_directory/main.ab" \
    -o "$output_directory/main") > "$output_directory/out.txt" 2>&1; then
    echo "rewritten module diagnostics: the build was expected to fail" >&2
    exit 1
fi
location=$(grep -m1 "^source\[semantic\]:.*shapes.ab:" "$output_directory/out.txt" || true)
[ -n "$location" ] || {
    echo "rewritten module diagnostics: no position in shapes.ab" >&2
    cat "$output_directory/out.txt" >&2
    exit 1
}
begin=$(echo "$location" | awk -F: '{print $(NF-1)}')
# The line and column of that offset in the file.
actual=$(head -c "$begin" "$project_root/$case_directory/shapes.ab" |
    awk 'END { print NR ":" length($0) + 1 }')
# The error is the initializer's: the string literal on the `val text` line.
expected=$(grep -n 'val text: int' "$project_root/$case_directory/shapes.ab" |
    awk -F: '{ line = $1; sub(/^[0-9]+:/, ""); print line ":" index($0, "\"not a number\"") }')
if [ "$actual" != "$expected" ]; then
    echo "rewritten module diagnostics: reported at $actual, expected $expected" >&2
    cat "$output_directory/out.txt" >&2
    exit 1
fi

# Compare every range of each kind with a direct build of the same file.
# Put a declaration before the error so the alias changes its byte offsets.
cd "$project_root"
out=build/rewritten-diagnostics
cp tests/cases/ct-rerun-place/budget.ab "$out/eval-site.ab"
cp tests/cases/ct-rerun-place/inlined.ab "$out/eval-rerun.ab"
cp tests/cases/modules/invalid-finalizer-parser-call.ab "$out/evaluator.ab"
cat >"$out/target.ab" <<'AB'
import "abla/unsafe/xtensa"
@export("probe")
trusted fun probe: void { nativeXtensaDelayCycles(8) }
fun main {}
AB
cat >"$out/export.ab" <<'AB'
import "abla/compiler"
fun before(): int = 0
fun unsupported(value: array<int>): array<int> = value
val exported = #compilerExportFunction(compilerFindFunction("unsupported"), "bad_export")
fun main {}
AB
cat >"$out/generic-helper.ab" <<'AB'
resource class Ticket(val value: int)
fun <T> invalidPop(xs: array<T>): T {
    val item = xs[xs.size - 1]
    xs.truncate(xs.size - 1)
    item
}
fun main: int {
    val xs = [Ticket(1)]
    val result = invalidPop(xs)
    result.value
}
AB
cat >"$out/kernel.ab" <<'AB'
fun before(): int = 0
@kernel
@launchBounds(0)
fun bad() {}
fun main {}
AB

ranges() {
    local kind=$1 entry=$2 log=$3 status=0
    ABLA_COMPILE_EVAL=jit "$compiler" build "$entry" --fast --no-cache -o "$out/program" >"$log" 2>&1 || status=$?
    if [[ $status != 1 ]] || ! grep -E "^source\[$kind\]:.*/$kind\.ab:[0-9]+:[0-9]+$" "$log"; then
        echo "expected a $kind diagnostic in $entry (exit $status)" >&2
        cat "$log" >&2
        exit 1
    fi
}

failed=0
for kind in eval-site eval-rerun evaluator export generic-helper kernel target; do
    printf 'import "%s.ab" as user\nfun main { user.main() }\n' "$kind" >"$out/alias.ab"
    ranges "$kind" "$out/$kind.ab" "$out/$kind.direct.log" >"$out/$kind.direct"
    ranges "$kind" "$out/alias.ab" "$out/$kind.alias.log" >"$out/$kind.alias"
    diff -u "$out/$kind.direct" "$out/$kind.alias" || failed=1
done
# The generic's own error and related note also carry marked identities.
# Mapping their positions must leave the instance name available for display.
for mode in direct alias; do
    log="$out/generic-helper.$mode.log"
    grep -F 'context[generic-instance]: invalidPop<Ticket>' "$log" >/dev/null
    grep -E '^source\[(semantic|related)\]:' "$log" >"$out/places.$mode"
done
diff -u "$out/places.direct" "$out/places.alias" || failed=1
exit "$failed"

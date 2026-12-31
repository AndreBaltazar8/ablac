#!/usr/bin/env bash
set -euo pipefail
compiler=${1:-build/ablac}
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
export ABLA_SYSROOT=${ABLA_SYSROOT:-$project_root}
output_directory="$project_root/build/compile-effect-path"
mkdir -p "$output_directory"
# The first pass sees the callees before their masks grow. Repeated reads
# and a cycle must still propagate the denial all the way back to outer.
cat >"$output_directory/transfer.ab" <<'SRC'
import "abla/compiler"
compile fun outer(): string = middle() + middle()
compile fun middle(): string = inner(false)
compile fun inner(recur: bool): string =
    if (recur) middle() else compilerEnvironment("ABLA_COMPILE_TEST_INPUT")
fun main: int = (#outer()).size
SRC
for mode in walk 1; do
    status=0
    ABLA_COMPILE_EFFECT_CHECK=$mode "$compiler" check --no-cache "$output_directory/transfer.ab" \
        >"$output_directory/transfer.$mode" 2>&1 || status=$?
    [[ $status == 1 ]] && grep -Fq 'compile.effect-denied:environment:outer->middle->inner->compilerEnvironment' \
        "$output_directory/transfer.$mode" || { cat "$output_directory/transfer.$mode" >&2; exit 1; }
done
cmp "$output_directory/transfer.walk" "$output_directory/transfer.1"

# The primary belongs to the first denied call in the companion file, even
# after multibyte text. The grant still belongs to the entry's compile site.
# A later unknown name must get its own location back in the entry file.
cat >"$output_directory/helper.ab" <<'SRC'
import "abla/csv/file"
import "abla/fs"
fun count(): int {
    // 🍵
    val opened = csvFile(Path("people.csv"))
    val second = csvFile(Path("people.csv"))
    0
}
SRC
cat >"$output_directory/main.ab" <<'SRC'
import "helper.ab"
fun wrap(): int = count()
val total = #wrap()
val after = missingAfter
fun main: int = total
SRC
log="$output_directory/location.log"
if "$compiler" --emit-llvm "$output_directory/main.ab" >/dev/null 2>"$log"; then
    echo "expected CSV file denial" >&2
    exit 1
fi
grep -Fxq "source[semantic]:$output_directory/helper.ab:88:115" "$log" &&
    grep -Fq " --> $output_directory/helper.ab:5:18" "$log" &&
    grep -Fxq "source[site]:$output_directory/main.ab:57:64" "$log" &&
    grep -Fxq "source[semantic]:$output_directory/main.ab:77:89" "$log" ||
    { cat "$log" >&2; exit 1; }
"$compiler" build "$project_root/tests/cases/compiler/compile-effect-path.ab" \
    -o "$output_directory/regression" --fast
set +e
ABLA_MAX_SECONDS=5 ABLA_MAX_MEMORY_MB=256 \
    "$project_root/tools/run-limited.sh" "$output_directory/regression"
status=$?
set -e
if [[ $status -ne 42 ]]; then
    printf 'compile-effect graph regression returned %s, expected 42\n' "$status" >&2
    exit 1
fi
for kind in filesystem environment network write clock generic-receiver; do
    set +e
    ABLA_MAX_SECONDS=30 "$project_root/tools/run-limited.sh" "$compiler" \
        build "$project_root/tests/cases/bootstrap/invalid-compile-effect-$kind.ab" \
        -o "$output_directory/denied" --fast \
        > "$output_directory/$kind.log" 2>&1
    status=$?
    set -e
    if [[ $status -eq 0 || $status -eq 124 ]]; then
        printf 'expected bounded compile-effect rejection: %s (status %s)\n' "$kind" "$status" >&2
        exit 1
    fi
    rg -q 'compile.effect-denied:' "$output_directory/$kind.log"
done
printf '%s\n' 'compile-effect paths: recursive graph bounded, real effect paths and denial checks preserved'

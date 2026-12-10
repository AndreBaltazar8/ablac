#!/usr/bin/env bash
# The `Text` interface (abla/text/render): a class that declares `: Text` is written in a string template by its `text()`.
# The accepted forms run in tests/cases/modules/text-interface.ab (interp/jit/auto rows in tests/cases/parity/expected-pass.txt);
# here each refused form is rejected with its own error, the help line names Text, and println/print take a Text (println.ab).
set -euo pipefail
compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/text-interface"
mkdir -p "$output_directory"

fixtures=(
    invalid-no-conformance
    invalid-nullable
    invalid-bound
    invalid-resource
    invalid-class-without-text
)
diagnostics=(
    'string.interpolation:Point'
    'string.interpolation:nullable:Point'
    'generic.bound:show:T:i64:Text'
    'interface.resource-into-plain:Text:Ticket'
    'string.interpolation:Point'
)
index=0
while [[ $index -lt ${#fixtures[@]} ]]; do
    fixture=${fixtures[$index]}
    expected=${diagnostics[$index]}
    output="$output_directory/$fixture"
    rm -f "$output"
    set +e
    "$compiler" build "$project_root/tests/cases/text-interface/$fixture.ab" -o "$output" >"$output.out" 2>"$output.err"
    status=$?
    set -e
    if [[ $status -ne 1 ]] || ! grep -Fq "$expected" "$output.err"; then
        echo "text-interface: $fixture was not rejected with $expected" >&2
        sed -n '1,40p' "$output.err" >&2
        exit 1
    fi
    [[ ! -e $output ]] || exit 1
    index=$((index + 1))
done
# The help says how to make a class one.
grep -Fq 'implements `Text`' "$output_directory/invalid-class-without-text.err" ||
    { echo "text-interface: the refusal of a class does not name Text" >&2; exit 1; }
# println and print take a Text: the program's output is exactly what is expected.
"$compiler" build "$project_root/tests/cases/text-interface/println.ab" -o "$output_directory/println" > "$output_directory/println.build" 2>&1 ||
    { echo "text-interface: the println case did not build" >&2; sed -n '1,20p' "$output_directory/println.build" >&2; exit 1; }
"$project_root/tools/run-limited.sh" "$output_directory/println" > "$output_directory/println.out" 2>&1 ||
    { echo "text-interface: the println case failed" >&2; cat "$output_directory/println.out" >&2; exit 1; }
cmp -s "$output_directory/println.out" "$project_root/tests/cases/text-interface/println.expected" ||
    { echo "text-interface: the println case printed" >&2; cat "$output_directory/println.out" >&2; exit 1; }
echo "text-interface: ${#fixtures[@]} refused forms rejected, println and print take a Text"

# A dependency can provide a Text value while the unqualified console functions still need imports.
missing="$output_directory/print-imports.ab"
missing_log="$output_directory/print-imports.log"
cp "$project_root/tests/cases/text-interface/"print-imports{,-value}.ab "$output_directory/"
if "$compiler" build "$missing" --fast -o "$output_directory/print-imports" > "$missing_log" 2>&1; then
    echo "text-interface: the missing console imports were not diagnosed" >&2
    exit 1
fi
grep -qxF 'help: `println` is declared in abla/text/render; add `import "abla/text/render"`' "$missing_log" &&
    grep -qxF 'help: `print` is declared in abla/io; add `import "abla/io"`' "$missing_log" ||
    { echo "text-interface: console import hints did not match the argument types" >&2; cat "$missing_log" >&2; exit 1; }
"$compiler" fix-imports "$missing" > "$missing_log" 2>&1 ||
    { echo "text-interface: fix-imports failed" >&2; cat "$missing_log" >&2; exit 1; }
grep -qxF 'import "abla/text/render"' "$missing"
grep -qxF 'import "abla/io"' "$missing"
"$compiler" build "$missing" --fast -o "$output_directory/print-imports" > "$missing_log" 2>&1 ||
    { echo "text-interface: fixed program did not build" >&2; cat "$missing_log" >&2; exit 1; }
[[ $("$project_root/tools/run-limited.sh" "$output_directory/print-imports") == $'rendered\nplain' ]]
echo "text-interface: import hints and fix-imports select the console overloads by argument type"

#!/usr/bin/env bash
# The `Text` interface (abla/text/render): a class that declares `: Text` is written in a string template by its `text()`.
# The accepted forms run in tests/cases/modules/text-interface.ab (interp/jit/auto rows in tests/cases/parity/expected-pass.txt);
# here each refused form is rejected with its own error, and the help line names Text.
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
echo "text-interface: ${#fixtures[@]} refused forms rejected"

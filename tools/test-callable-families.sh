#!/usr/bin/env bash
set -euo pipefail

compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/callable-families"
source_file="$project_root/tests/cases/modules/callable-families.ab"
mkdir -p "$output_directory"

"$compiler" --emit-llvm "$source_file" > "$output_directory/program.ll"
opt -passes=verify -disable-output "$output_directory/program.ll"
"$compiler" build "$source_file" -o "$output_directory/program"
set +e
"$project_root/tools/run-limited.sh" "$output_directory/program"
status=$?
set -e
if [[ $status -ne 42 ]]; then
    echo "callable families: expected 42, got $status" >&2
    exit 1
fi

# A closure that changes a captured array or map is an FnMut: a `var` FnMut parameter takes it.
"$compiler" build "$project_root/tests/cases/modules/closure-collection-mutation.ab" -o "$output_directory/collection-mutation"
set +e
"$project_root/tools/run-limited.sh" "$output_directory/collection-mutation" > "$output_directory/collection-mutation.out"
status=$?
set -e
if [[ $status -ne 42 ]] || [[ $(cat "$output_directory/collection-mutation.out") != "1 2 0 2 5 0 3 3 3 0 4 5" ]]; then
    echo "callable families: closure-collection-mutation expected 42 and its line, got $status" >&2
    cat "$output_directory/collection-mutation.out" >&2
    exit 1
fi

# A lambda's `var` parameter, written or taken from the expected type, as Mutex.with and a context route take one.
"$compiler" build "$project_root/tests/cases/modules/lambda-var-parameter.ab" -o "$output_directory/lambda-var-parameter"
set +e
"$project_root/tools/run-limited.sh" "$output_directory/lambda-var-parameter" > "$output_directory/lambda-var-parameter.out"
status=$?
set -e
if [[ $status -ne 42 ]] || [[ $(cat "$output_directory/lambda-var-parameter.out") != "1 11 11 16 41 42 42 43 17 17 2 2" ]]; then
    echo "callable families: lambda-var-parameter expected 42 and its line, got $status" >&2
    cat "$output_directory/lambda-var-parameter.out" >&2
    exit 1
fi

# A lambda where the expected function type returns an interface (a Result among them) returns that interface.
"$compiler" build "$project_root/tests/cases/modules/lambda-interface-result.ab" -o "$output_directory/lambda-interface-result"
set +e
"$project_root/tools/run-limited.sh" "$output_directory/lambda-interface-result" > "$output_directory/lambda-interface-result.out"
status=$?
set -e
if [[ $status -ne 42 ]] || [[ $(cat "$output_directory/lambda-interface-result.out") != $'ticket 7\nreleased 7\n9 9 3 true true true 9 10 12 1' ]]; then
    echo "callable families: lambda-interface-result expected 42 and its lines, got $status" >&2
    cat "$output_directory/lambda-interface-result.out" >&2
    exit 1
fi

fixtures=(
    invalid-fnmut-parameter-mode
    invalid-fnonce-parameter-mode
    invalid-fnmut-copy
)
diagnostics=(
    'ownership.fnmut-parameter-mode:invoke'
    'ownership.fnonce-parameter-mode:invoke'
    'ownership.move-required:local.copied:callback'
)
# A closure that changes a captured array or map, directly, through a field, an element or `this`, is no plain function.
for method in append take-at truncate clear map-set map-remove map-clear map-take index field generic-field this implicit-field; do
    fixtures+=("invalid-closure-collection-$method")
    diagnostics+=(':function:()->void:mut:function:()->void')
done
fixtures+=(invalid-closure-collection-stored)
diagnostics+=('constructor.argument:Box')
# A lambda's `var` parameter follows a function's: a resource lent to it isn't kept, returned or moved out; an integer isn't lent;
# and where the expected type says `var`, a lambda without it is another function type.
fixtures+=(invalid-lambda-var-parameter-kept invalid-lambda-var-parameter-returned invalid-lambda-var-parameter-moved
    invalid-lambda-var-parameter-type invalid-lambda-var-parameter-mode)
diagnostics+=('ownership.borrow-escape:append:ticket' 'ownership.borrow-escape:lambda:ticket' 'move.local'
    'ownership.mutable-borrow-type:lambda' ':function:(var:Tally,var:Tally)->i64:function:(var:Tally,Tally)->i64')
# A lambda that returns an interface keeps a named function's checks: each `return`, FnMut, a region's memory, a resource in a
# plain interface.
fixtures+=(invalid-lambda-interface-return invalid-lambda-interface-fnmut invalid-lambda-interface-region invalid-lambda-interface-affine)
diagnostics+=('return.type@' 'initializer is `mut:function:(int)->Shape`' 'region.escape:append'
    'interface.affine-into-plain:Result<Ticket>:Ok<Ticket>')

index=0
while [[ $index -lt ${#fixtures[@]} ]]; do
    fixture=${fixtures[$index]}
    output="$output_directory/$fixture"
    rm -f "$output"
    set +e
    "$compiler" build \
        "$project_root/tests/cases/bootstrap/$fixture.ab" \
        -o "$output" >"$output.out" 2>"$output.err"
    fixture_status=$?
    set -e
    if [[ $fixture_status -ne 1 ]] ||
        ! grep -Fq "${diagnostics[$index]}" "$output.err"; then
        echo "callable families: ${fixtures[$index]} diagnostic mismatch" >&2
        sed -n '1,80p' "$output.err" >&2
        exit 1
    fi
    [[ ! -e $output ]] || exit 1
    index=$((index + 1))
done

echo 'callable families: Fn/FnMut/FnOnce inference, capture, staging, and LLVM passed'

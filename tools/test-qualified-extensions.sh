#!/usr/bin/env bash
# Extensions of another module's class (tests/qualified-extensions): `fun geo.Square.label()` and `var geo.Square.tag` through an
# import alias, and `extend Square : Named` in a module that imports the class's module plainly (which once named a `Square` of its
# own: `interface.extend-unknown`, and `E_IMPORT_UNQUALIFIED_AMBIGUOUS` for a module importing both). Each program builds and
# exits 42, the formatter reads the qualified receivers (it once refused them as syntax errors) and leaves them unchanged, and
# fix-imports finds nothing missing.
set -euo pipefail

compiler=${1:-build/ablac}
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
if [[ $compiler != /* ]]; then compiler="$project_root/$compiler"; fi
output="$project_root/build/qualified-extensions"
rm -rf -- "$output"
mkdir -p -- "$output"
cp -- "$project_root"/tests/qualified-extensions/*.ab "$output/"

for program in main unaliased; do
    "$compiler" build "$output/$program.ab" -o "$output/$program"
    status=0
    "$output/$program" || status=$?
    if [[ $status -ne 42 ]]; then
        printf '%s returned %d, expected 42\n' "$program" "$status" >&2
        exit 1
    fi
done

if ! "$compiler" fmt --check "$output"/*.ab >"$output/fmt.log" 2>&1; then
    echo 'ablac fmt --check: the fixtures did not format unchanged' >&2
    cat "$output/fmt.log" >&2
    exit 1
fi

for program in main unaliased; do
    "$compiler" fix-imports "$output/$program.ab" --dry-run >"$output/$program.fix.log" 2>&1
    if ! grep -F 'would add 0 import(s) in 0 file(s); 0 name(s) left unresolved' "$output/$program.fix.log" >/dev/null; then
        printf 'fix-imports %s: expected nothing to add\n' "$program" >&2
        cat "$output/$program.fix.log" >&2
        exit 1
    fi
done

echo 'qualified extensions: ok'

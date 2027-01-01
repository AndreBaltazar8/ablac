#!/usr/bin/env bash
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
out=build/array-mapped
mkdir -p "$out"
cases=tests/cases/array-mapped

"$compiler" build "$cases/main.ab" --fast --strict-imports --no-cache -o "$out/test"
"$out/test" > "$out/actual"
printf '4 10 6 3\n3 2 5 3 0\na! bc! a 9\ntea=2 milk=1 1 tea a 7 4\n' > "$out/expected"
cmp "$out/expected" "$out/actual"

# A callback whose result may be null, in every kind of function type.
"$compiler" build "$cases/nullable-result.ab" --fast --strict-imports --no-cache -o "$out/nullable-result"
"$out/nullable-result" > "$out/nullable-result.actual"
printf '1 -1 3 4 -1 7 -1 1 -1 | -1 -8 3 two | 0 10 6 7 | -1 5 -1 -1 7 6\n' > "$out/nullable-result.expected"
cmp "$out/nullable-result.expected" "$out/nullable-result.actual"

for fixture in resource-input resource-output resource-instance resource-field; do
    if "$compiler" build "$cases/$fixture.ab" --fast --strict-imports --no-cache \
        -o "$out/$fixture" > "$out/$fixture.log" 2>&1; then
        echo "array.mapped accepted $fixture" >&2
        exit 1
    fi
    grep -F 'error[E_CT_PANIC]: array.mapped requires copyable input and output elements' \
        "$out/$fixture.log" >/dev/null
done

echo 'array.mapped preserves order, infers result types and rejects resource elements'

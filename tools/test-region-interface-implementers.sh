#!/usr/bin/env bash
# A call on an interface in a region is judged by the types that implement the interface and by its default bodies, not by every method
# of the same name in the program: a class that is no implementer and stores its argument in a module value does not make the call
# refused (allowed.ab exits 27). An implementer that stores it, a default body that stores it, a sub-interface's implementer and the
# function of an `extend T : I` that stores it still do (refused.ab).
set -euo pipefail

compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cases="$project_root/tests/cases/region-interface-implementers"
output_directory="$project_root/build/region-interface-implementers"
rm -rf "$output_directory"
mkdir -p "$output_directory"

"$compiler" build "$cases/allowed.ab" -o "$output_directory/allowed"
status=0
"$project_root/tools/run-limited.sh" "$output_directory/allowed" || status=$?
[[ $status == 27 ]] ||
    { echo "region interface implementers: allowed exited $status, not 27" >&2; exit 1; }

if "$compiler" build "$cases/refused.ab" -o "$output_directory/refused" \
    > "$output_directory/refused.err" 2>&1; then
    echo "region interface implementers: refused.ab compiled" >&2; exit 1
fi
for member in viaSink viaLabelled viaBase viaPicker viaNullable; do
    count=$(grep -cxF "error[E_SEMANTIC]: region.call-retention:$member" "$output_directory/refused.err" || true)
    [[ $count == 1 ]] ||
        { echo "region interface implementers: expected one refusal of $member, got $count" >&2
          cat "$output_directory/refused.err" >&2; exit 1; }
done
echo "region interface implementers: an interface call in a region is judged by its implementers; one that retains is still refused"

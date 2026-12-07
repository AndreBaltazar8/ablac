#!/usr/bin/env bash
# An extension's receiver may be any type (array<T>, Map<K, V>, T?), and a
# malformed receiver is one error.
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/extension-receivers"
mkdir -p "$output_directory"
cases="$project_root/tests/cases/modules"

"$compiler" build "$cases/extension-receiver-types.ab" -o "$output_directory/types" >/dev/null
actual=$("$output_directory/types")
[[ $actual == "6 2 true false" ]] || { echo "extension receivers: '$actual'"; exit 1; }

set +e
diagnostics=$("$compiler" build "$cases/invalid-extension-receiver.ab" -o "$output_directory/invalid" 2>&1)
status=$?
set -e
[[ $status -ne 0 ]] || { echo "invalid receiver: built"; exit 1; }
[[ $(grep -c '^error\[' <<<"$diagnostics") -eq 1 && $diagnostics == *E_PARSE_EXTENSION_RECEIVER* ]] ||
    { echo "invalid receiver:"; echo "$diagnostics"; exit 1; }
# An interface's extension on a class that implements it, the more specific first; and not on one that does not.
"$compiler" build "$cases/interface-extension-receiver.ab" -o "$output_directory/interface" >/dev/null
set +e
actual=$("$output_directory/interface")
status=$?
set -e
[[ $status -eq 42 && $actual == $'8 12 shape plate solid\ntrue true true d\nholds holds int 1 holds holds int 4 7 5' ]] ||
    { echo "interface extension receivers ($status): '$actual'"; exit 1; }
set +e
diagnostics=$("$compiler" build "$cases/invalid-interface-extension-receiver.ab" -o "$output_directory/invalid-interface" 2>&1)
status=$?
set -e
[[ $status -ne 0 && $(grep -c '^error\[' <<<"$diagnostics") -eq 1 && $diagnostics == *method.unknown:Stone.twice* ]] ||
    { echo "interface extension on a class that is no Shape:"; echo "$diagnostics"; exit 1; }
echo "extension receivers: array<int>, Map<string, int>, string?, an interface's on its classes; a malformed one is one error"

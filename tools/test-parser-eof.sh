#!/usr/bin/env bash
# A declaration modifier that ends the file (`resource`, `compile`, `trusted`, `noescape`, `extern`: what an editor holds while one types)
# is an error of the parser with a place, not a compiler that stops with "panic: index 2 out of bounds for array of size 2" (found by
# tools/source-fuzz on a 9-byte file). Each word alone, with and without a space after it, and after another modifier, in files that end there.
set -euo pipefail
compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/parser-eof"
mkdir -p "$output_directory"
count=0
while IFS= read -r source; do
    printf '%s' "$source" > "$output_directory/eof.ab"
    set +e
    timeout 60 "$compiler" build "$output_directory/eof.ab" -o "$output_directory/eof" > "$output_directory/out.txt" 2>&1
    status=$?
    set -e
    if grep -q 'panic' "$output_directory/out.txt" || [[ $status -ne 1 ]] || ! grep -q '^error\[' "$output_directory/out.txt"; then
        echo "parser eof: '$source' (exit $status): $(head -c 200 "$output_directory/out.txt" | tr '\n' ' ')"
        exit 1
    fi
    count=$((count + 1))
done <<'WORDS'
resource
resource 
compile
compile 
trusted
trusted 
noescape
noescape 
extern
extern 
compile extern
trusted noescape
noescape trusted
trusted extern
resource class
compile fun
fun
class
val
var
import
type
interface
WORDS
echo "parser eof: $count files that end in a modifier or a keyword are errors with a place, not a panic"

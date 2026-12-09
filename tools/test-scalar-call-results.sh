#!/usr/bin/env bash
# A call whose answer reaches the program erased, a function value's (nullable or not) or a runtime intrinsic's, answers a native
# int when its type is one (tests/cases/modules/scalar-call-results.ab): the program's answers are the same, and in its IR the
# loops whose counter such a call assigns call no erased `+`, `<`, `==` or `%` of the runtime.
set -euo pipefail

compiler=${1:-build/ablac.bin}
[[ $compiler == /* ]] || compiler=$PWD/$compiler
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
case_file="$project_root/tests/cases/modules/scalar-call-results.ab"
output_directory="$project_root/build/scalar-call-results"
mkdir -p "$output_directory"
fail() { echo "scalar call results: $1" >&2; exit 1; }

"$compiler" build "$case_file" -o "$output_directory/main"
set +e
output=$("$output_directory/main")
status=$?
set -e
[[ $status -eq 42 && $output == '107 3' ]] || fail "the program exited $status and printed $output, not 42 and 107 3"

"$compiler" --emit-llvm "$case_file" > "$output_directory/main.ll"
for name in walk findAll; do
    group=$(sed -n "s/^attributes #\([0-9]*\) = {.*\"abla.source\"=\"$name\".*/\1/p" "$output_directory/main.ll" | head -n 1)
    [[ -n $group ]] || fail "no function $name in the IR"
    erased=$(awk -v group="#$group {" 'index($0, "define ") == 1 { inside = index($0, group) > 0 }
        inside && /call void @abla_(add|less|equal|remainder)\(/ { count++ } END { print count + 0 }' "$output_directory/main.ll")
    [[ $erased -eq 0 ]] || fail "$name still calls the runtime's erased arithmetic ($erased calls)"
done
echo "scalar call results: a counter assigned from a function value's or an intrinsic's int answer stays native"

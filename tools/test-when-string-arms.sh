#!/usr/bin/env bash
# A `when` over a string compares each arm as `==` of two strings does (tests/cases/modules/when-string-arms.ab): the
# program's answers are those of the erased comparison it used before (a literal, a slice, a concatenation, an
# interpolation, an element and a borrowed field all match by their bytes; a nullable subject meets its `null` arm), and
# its IR calls the string comparison, not the erased one, in the `when` over a string; the nullable one keeps it.
set -euo pipefail

compiler=${1:-build/ablac.bin}
[[ $compiler == /* ]] || compiler=$PWD/$compiler
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
case_file="$project_root/tests/cases/modules/when-string-arms.ab"
output_directory="$project_root/build/when-string-arms"
mkdir -p "$output_directory"
fail() { echo "when string arms: $1" >&2; exit 1; }

"$compiler" build "$case_file" -o "$output_directory/main"
set +e
output=$("$output_directory/main")
status=$?
set -e
[[ $status -eq 42 && $output == 40 ]] || fail "the program exited $status and printed $output, not 42 and 40"

"$compiler" --emit-llvm "$case_file" > "$output_directory/main.ll"
# The calls in the body of the function whose source is `name` (its attribute group names it).
calls() {
    local group
    group=$(sed -n "s/^attributes #\([0-9]*\) = {.*\"abla.source\"=\"$1\".*/\1/p" "$output_directory/main.ll" | head -n 1)
    [[ -n $group ]] || fail "no function $1 in the IR"
    awk -v group="#$group {" 'index($0, "define ") == 1 { inside = index($0, group) > 0 } inside && /call / { print }' \
        "$output_directory/main.ll"
}
pick=$(calls pick)
grep -q '@abla_string_equal_bool' <<<"$pick" || fail "pick's when does not compare with the string comparison"
! grep -q '@abla_equal(' <<<"$pick" || fail "pick's when still calls the erased comparison"
grep -q '@abla_equal(' <<<"$(calls pickMaybe)" || fail "the nullable subject's when no longer calls the erased comparison"
echo "when string arms: a string when compares with the string comparison, and answers as before"

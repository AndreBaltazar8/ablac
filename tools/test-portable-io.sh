#!/usr/bin/env bash
set -euo pipefail

compiler=${1:-build/ablac}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_directory="$project_root/build/portable-io"
mkdir -p "$output_directory"

"$compiler" build "$project_root/tests/cases/modules/portable-io.ab" \
    -o "$output_directory/program"

set +e
"$project_root/tools/run-limited.sh" "$output_directory/program" \
    > "$output_directory/actual.txt"
status=$?
set -e
if [[ $status -ne 42 ]]; then
    echo "portable io: expected status 42, got $status" >&2
    exit 1
fi

printf 'Hello, world!\nportable io\n' > "$output_directory/expected.txt"
if ! cmp "$output_directory/expected.txt" "$output_directory/actual.txt"; then
    echo 'portable io: println/print output mismatch' >&2
    exit 1
fi

echo 'portable io: target-backed libc-free print + println surface passed'

# A negative limit consumes nothing, overflow stops after one extra byte,
# and repeated EOF succeeds even with a zero limit.
"$compiler" build "$project_root/tests/cases/io/stdin.ab" --fast -o "$output_directory/stdin"
check_stdin() {
    "$output_directory/stdin" < "$output_directory/input" > "$output_directory/actual"
    cmp "$output_directory/expected" "$output_directory/actual"
}
printf 'abc' > "$output_directory/input"
printf 'stdin.limit:-1ok:3:abcok:0:ok:0:' > "$output_directory/expected"
check_stdin
printf 'abcd🍵\r\n\000x' > "$output_directory/input"
printf 'stdin.limit:-1stdin.tooLarge:3ok:8:🍵\r\n\000xok:0:' > "$output_directory/expected"
check_stdin
# The default limit, with a byte left after overflow for the zero limit.
dd if=/dev/zero of="$output_directory/input" bs=1048582 count=1 2>/dev/null
printf 'stdin.limit:-1stdin.tooLarge:3stdin.tooLarge:1048576stdin.tooLarge:0' > "$output_directory/expected"
check_stdin
"$output_directory/stdin" <&- > "$output_directory/actual"
printf 'stdin.limit:-1stdin.read:9stdin.read:9stdin.read:9' > "$output_directory/expected"
cmp "$output_directory/expected" "$output_directory/actual"

#!/usr/bin/env bash
# What a Mutex or Shared owns has one name (src/shared_payload.ab): tests/cases/shared-payload has programs that keep a second name for it
# (refused-*) and ones that do not (accepted-*), by what they do: taken/ takes values out in a `with` callback, given/ puts them in, and
# returned/ makes one the callback's result. The accepted ones of returned/ also run, collecting at every allocation: what left is alive.
set -euo pipefail

compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cases="$project_root/tests/cases/shared-payload"
output_directory="$project_root/build/shared-payload"
mkdir -p "$output_directory"
fail() {
    echo "shared payload: $1" >&2
    exit 1
}

check_case() {
    local file=$1 name log status=0
    name=$(basename "$file" .ab)
    log="$output_directory/$name.log"
    "$compiler" check "$file" > "$log" 2>&1 || status=$?
    case $name in
        accepted-*) [[ $status -eq 0 ]] || { echo "shared payload: $name was refused" >&2; cat "$log" >&2; return 1; } ;;
        refused-*)
            if [[ $status -eq 0 ]]; then echo "shared payload: $name was accepted" >&2; return 1; fi
            grep -q '^detail: ownership\.shared-' "$log" || { echo "shared payload: $name was refused for another reason" >&2; cat "$log" >&2; return 1; } ;;
        *) echo "shared payload: $name has no verdict in its name" >&2; return 1 ;;
    esac
}
run_case() {
    local file=$1 name program
    name=$(basename "$file" .ab)
    program="$output_directory/$name"
    "$compiler" build --fast --no-debug "$file" -o "$program" > "$program.log" 2>&1 || { cat "$program.log" >&2; return 1; }
    ABLA_GC_STRESS=1 ABLA_GC_POISON=1 timeout 60 "$program" > "$program.out" 2>&1 || { echo "shared payload: $name failed" >&2; cat "$program.out" >&2; return 1; }
    sed -n '/^\/\/ output:$/,$p' "$file" | sed '1d; s|^// ||' > "$program.expected"
    [[ -s $program.expected ]] || { echo "shared payload: $name says no output" >&2; return 1; }
    cmp -s "$program.expected" "$program.out" || { echo "shared payload: $name printed something else" >&2; diff "$program.expected" "$program.out" >&2; return 1; }
}
export -f check_case run_case
export compiler output_directory
printf '%s\0' "$cases"/*/*.ab | xargs -0 -n 1 -P 4 bash -c 'check_case "$1"' check || fail "see above"

printf '%s\0' "$cases"/returned/accepted-*.ab | xargs -0 -n 1 -P 4 bash -c 'run_case "$1"' run || fail "see above"

# The sentence, the place that shows it and the way out.
said() { grep -Fq -- "$2" "$output_directory/$1.log" || { cat "$output_directory/$1.log" >&2; fail "$1 does not say: $2"; }; }
said refused-early-return 'In `take`, a part of what this `Mutex` owns can be reached through the global `kept` after the lock'
said refused-early-return 'note: this path ends without a new value in its place'
said refused-early-return 'refused-early-return.ab:7:'
said refused-two-fields-same-list 'note: it is read again here, before a new value takes its place'
said refused-holder-kept-too 'note: it is read again here, before a new value takes its place'
said refused-inner-object-replaced-by-another 'note: the object it is in is replaced here'
said refused-palette 'can still be reached through the global `job`'
said refused-palette 'help: Store a copy'
said refused-append-outside-job 'help: Store a copy, or create a new value inside `with`.'
said refused-shared-used-after 'help: Use the value before handing it over, or keep an independent copy.'
said refused-used-after 'In `main`, `r` is used after it, or a part of it, went into a `Mutex`'
said refused-not-moved 'help: Hand it over with `move(...)`'
said refused-parameter 'but the caller still has it'
said refused-shared 'goes into a `Shared`'
said refused-callback-known-at-run-time 'detail: ownership.shared-callback'
said refused-element 'can be reached through the callback'"'"'s result after the lock'
said refused-element 'help: Copy it, take it out with `takeAt` or `take`, or store a new value in its place on every path.'
said refused-replaced-on-one-branch 'note: this path ends without a new value in its place'
echo "shared payload: every case has its verdict and its message"

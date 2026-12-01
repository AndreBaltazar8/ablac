#!/usr/bin/env bash
# PATH search for a command started by bare name (tests/cases/process-path-search): a directory or a file without the execute bit
# is passed over for a later entry's program, and a link to a program is followed. POSIX hosts only.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
case $(uname -s) in Linux|Darwin) ;; *) echo 'process path search: skipped (POSIX hosts only)'; exit 0 ;; esac
out="$root/build/process-path-search"
rm -rf "$out"
mkdir -p "$out/work/dir/tool" "$out/work/plain" "$out/work/real" "$out/work/linked"
work="$out/work"
chmod 755 "$work/dir/tool"
printf '#!/bin/sh\necho plain tool\n' > "$work/plain/tool"; chmod 644 "$work/plain/tool"
printf '#!/bin/sh\necho real tool\n' > "$work/real/tool"; chmod 755 "$work/real/tool"
ln -s ../real/tool "$work/linked/other"

source="$root/tests/cases/process-path-search/main.ab"
expected=$(sed -n '/^\/\/ output:$/,$p' "$source" | sed '1d; s|^// ||')
"$compiler" build "$source" -o "$out/program" --fast > "$out/build.log" 2>&1 || { cat "$out/build.log" >&2; exit 1; }
result=$(cd "$work" && timeout 60 env PATH="$work/dir:$work/plain:$work/real:$work/linked:/usr/bin:/bin" "$out/program" 2>&1) || result="failed: $result"
[[ $result == "$expected" ]] || { echo "process-path-search: got" >&2; echo "$result" >&2; echo "expected" >&2; echo "$expected" >&2; exit 1; }
echo 'process path search: a directory and a file that cannot run are passed over, a link is followed'

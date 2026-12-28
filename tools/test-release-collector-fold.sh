#!/usr/bin/env bash
# A program without threads must never write the allocator values the prebuilt release collector has folded in (fixedAllocatorGlobals,
# runtime/abla_release_collector.h). One write and the static toolchain can't make or use that object: packaging it fails.
# Usage: tools/test-release-collector-fold.sh [compiler]
set -euo pipefail
export LC_ALL=C
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
compiler=${1:-build/ablac}
out=build/release-collector-fold
rm -rf "$out"
mkdir -p "$out"
"$compiler" --emit-llvm tests/cases/libc-imports/hello.ab > "$out/hello.ll"
names=$(sed -n 's/^ *{"\(abla_global_[0-9_]*\)", \([0-9]*\)L*}.*/\1 \2/p' runtime/abla_release_collector.h)
[[ $(wc -l <<< "$names") -eq 3 ]] || { echo 'release collector: expected three folded values in runtime/abla_release_collector.h' >&2; exit 1; }
while read -r name initial; do
    grep -qE "^@$name = internal .*global i64 $initial(,|$)" "$out/hello.ll" ||
        { echo "release collector: @$name is missing or doesn't start at $initial" >&2; exit 1; }
    awk -v name="@$name" '
        /^define/ { inside = $0 }
        index($0, name ",") && $0 !~ /^@/ && $0 !~ / = load i64, ptr / { print inside; print; bad = 1 }
        END { exit bad }' "$out/hello.ll" > "$out/uses.txt" ||
        { echo "release collector: a program without threads does more than read @$name:" >&2; cat "$out/uses.txt" >&2; exit 1; }
done <<< "$names"
echo 'release collector: the folded allocator values stay fixed in a program without threads'

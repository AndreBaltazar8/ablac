#!/usr/bin/env bash
# Every extension in the four modules must be automatic (src/prelude.ab) or explicitly imported.
# Keep the latter here as exact rows so a missing declaration also fails.
# Usage: tools/test-prelude-index.sh
set -euo pipefail
export LC_ALL=C
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
mkdir -p build/prelude-index
sed -n '/^fun bootstrapPreludeRows/,/^]/p' src/prelude.ab | sed -n 's/^ *"\(.*\)",\{0,1\}$/\1/p' > build/prelude-index/table.txt
sort -c build/prelude-index/table.txt
cat >> build/prelude-index/table.txt <<'EOF'
addChecked abla/integer
getOrNull abla/array,abla/text
ifEmpty abla/text
lines abla/text
mulChecked abla/integer
parseDigits abla/integer
removeLastOrNull abla/array
splitExact abla/text
subChecked abla/integer
EOF
sort -o build/prelude-index/table.txt build/prelude-index/table.txt
tools/prelude-index.sh > build/prelude-index/modules.txt
if ! diff -u build/prelude-index/table.txt build/prelude-index/modules.txt; then
    echo "prelude index: src/prelude.ab's table differs from the standard library's (the left is the table); check the automatic and explicit lists" >&2
    exit 1
fi
sed -n '/^fun bootstrapPreludeElsewhereRows/,/^]/p' src/prelude.ab | sed -n 's/^ *"\(.*\)",\{0,1\}$/\1/p' > build/prelude-index/elsewhere-table.txt
tools/prelude-index.sh --elsewhere > build/prelude-index/elsewhere.txt
if ! diff -u build/prelude-index/elsewhere-table.txt build/prelude-index/elsewhere.txt; then
    echo "prelude index: bootstrapPreludeElsewhereRows differs from the library's (tools/prelude-index.sh --elsewhere prints it)" >&2
    exit 1
fi
echo "prelude index: $(wc -l < build/prelude-index/table.txt) names agree with the standard library"

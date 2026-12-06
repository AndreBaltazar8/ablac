#!/usr/bin/env bash
# The extension prelude's table (src/prelude.ab) is the one the standard library's modules make (tools/prelude-index.sh): a name added to
# abla/text, abla/array, abla/integer or abla/map without a row there (or a row whose module no longer declares it) fails here, as the
# builtin members' list does in tools/test-builtin-docs.sh.
# Usage: tools/test-prelude-index.sh
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
mkdir -p build/prelude-index
sed -n '/^fun bootstrapPreludeRows/,/^]/p' src/prelude.ab | sed -n 's/^ *"\(.*\)",\{0,1\}$/\1/p' > build/prelude-index/table.txt
tools/prelude-index.sh > build/prelude-index/modules.txt
if ! diff -u build/prelude-index/table.txt build/prelude-index/modules.txt; then
    echo "prelude index: src/prelude.ab's table differs from the standard library's (the left is the table); fix the table (tools/prelude-index.sh prints it)" >&2
    exit 1
fi
sed -n '/^fun bootstrapPreludeElsewhereRows/,/^]/p' src/prelude.ab | sed -n 's/^ *"\(.*\)",\{0,1\}$/\1/p' > build/prelude-index/elsewhere-table.txt
tools/prelude-index.sh --elsewhere > build/prelude-index/elsewhere.txt
if ! diff -u build/prelude-index/elsewhere-table.txt build/prelude-index/elsewhere.txt; then
    echo "prelude index: bootstrapPreludeElsewhereRows differs from the library's (tools/prelude-index.sh --elsewhere prints it)" >&2
    exit 1
fi
echo "prelude index: $(wc -l < build/prelude-index/table.txt) names agree with the standard library"

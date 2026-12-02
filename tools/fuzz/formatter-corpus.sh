#!/usr/bin/env bash
# Writes tools/fuzz/formatter-corpus.txt: the .ab files of stdlib/ and tests/cases/ the formatter campaign draws its inputs from, as
# the campaign's own walk would list them now (no hidden names, no link, at most 60000 bytes), sorted. The campaign reads that file, so
# a new test file does not change which files a seed picks; refresh the list on purpose, and run the campaign on the new list.
#   tools/fuzz/formatter-corpus.sh
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
cd "$root"
{
    echo "# The formatter campaign's corpus (tools/fuzz/formatter-corpus.sh writes it): one path from the repository root a line."
    find stdlib tests/cases -type f -name '*.ab' -size -60001c -not -path '*/.*' | LC_ALL=C sort
} > tools/fuzz/formatter-corpus.txt
echo "formatter corpus: $(grep -vc '^#' tools/fuzz/formatter-corpus.txt) files"

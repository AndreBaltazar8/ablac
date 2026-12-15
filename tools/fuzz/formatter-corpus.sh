#!/usr/bin/env bash
# No arguments: refresh the pinned seed inputs, then run the formatter campaign yourself.
# --audit [--check]: preview changes without writing. --check tests additions at every width with build/ablac.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
cd "$root"
export LC_ALL=C
list=tools/fuzz/formatter-corpus.txt
eligible() {
    find stdlib tests/cases -type f -name '*.ab' -size -60001c -not -path '*/.*' | sort
}

if (( $# == 0 )); then
    {
        echo "# The formatter campaign's corpus (tools/fuzz/formatter-corpus.sh writes it): one path from the repository root a line."
        eligible
    } > "$list"
    echo "formatter corpus: $(grep -vc '^#' "$list") files"
    exit 0
fi
if [[ $1 != --audit || $# -gt 2 || ( $# == 2 && $2 != --check ) ]]; then
    echo "usage: $0 [--audit [--check]]" >&2
    exit 2
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed '/^#/d; /^$/d' "$list" | sort -u > "$tmp/old"
eligible > "$tmp/new"
comm -13 "$tmp/old" "$tmp/new" > "$tmp/added"
comm -23 "$tmp/old" "$tmp/new" > "$tmp/dropped"
sed 's/^/added: /' "$tmp/added"
while IFS= read -r path; do
    reason=ineligible
    if [[ ! -e $path ]]; then reason=missing
    elif [[ -f $path && ! -L $path ]] && (( $(wc -c < "$path") > 60000 )); then reason=over-limit
    fi
    echo "$reason: $path"
done < "$tmp/dropped"
echo "formatter corpus: $(awk 'END {print NR}' "$tmp/added") added, $(awk 'END {print NR}' "$tmp/dropped") dropped"
if [[ ${2:-} == --check && -s $tmp/added ]]; then
    tools/fuzz/run --audit-formatter "$tmp/added"
fi

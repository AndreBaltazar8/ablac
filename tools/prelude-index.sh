#!/usr/bin/env bash
# Prints the library extensions checked against the prelude and explicit lists. For each name, the
# modules that declare a public extension function of it on a built-in receiver (string, array<T>, Map<K, V>, an integer type), one row
# `name module[,module]` sorted by name. The suite checks this against the automatic and explicit names.
#   tools/prelude-index.sh               the table
#   tools/prelude-index.sh --elsewhere   the names of it that another module of the library declares too (a class's method or an extension function), with those
#                                        modules (`name module[,module]`): bootstrapPreludeElsewhereRows
set -euo pipefail
export LC_ALL=C
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
if [[ ${1:-} == --elsewhere ]]; then
    for name in $(sed -n '/^fun bootstrapPreludeRows/,/^]/s/^ *"\([^ ]*\) .*/\1/p' src/prelude.ab); do
        files=$(grep -rlE "^[[:space:]]*((private|export|trusted|inline|override|open|abstract|@[A-Za-z_]+(\([^)]*\))?) +)*fun +(<[^>]*> *)?([A-Za-z0-9_<>?, ]+\.)?$name[(<]" stdlib/abla --include='*.ab' | grep -v -E '^stdlib/abla/(text|array|integer|map)/' || true)
        modules=""
        for file in $files; do
            directory=$(dirname "$file")
            while [[ ! -f $directory/entry.ab && $directory != stdlib/abla ]]; do directory=$(dirname "$directory"); done
            modules="$modules ${directory#stdlib/}"
        done
        modules=$(echo $modules | tr ' ' '\n' | sort -u | tr '\n' ',' | sed 's/,$//')
        if [[ -n $modules ]]; then echo "$name $modules"; fi
    done
    exit 0
fi
for module in abla/array abla/integer abla/map abla/text; do
    grep -E '^(export |trusted |inline |@[A-Za-z_]+(\([^)]*\))? )*fun (<[^>]*> *)?[A-Za-z0-9_<>?, ]+\.[A-Za-z0-9]+[(<: ]' "stdlib/$module/entry.ab" |
        sed -E 's/^.*fun (<[^>]*> *)?[A-Za-z0-9_<>?, ]+\.([A-Za-z0-9]+).*$/\2/' | sort -u | sed "s|\$| $module|"
done | sort -k1,1 -k2,2 | awk '{ if ($1 == name) modules = modules "," $2; else { if (name != "") print name " " modules; name = $1; modules = $2 } } END { if (name != "") print name " " modules }'

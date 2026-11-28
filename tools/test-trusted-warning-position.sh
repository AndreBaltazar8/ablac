#!/usr/bin/env bash
# A warn-phase trusted-only warning inside a module the build rewrites (its private names get the module's prefix) is
# placed in the module's file, as an error is (#1319): it named an offset into the rewritten source, lines past the
# site (http/async's line 807 came out as 1008). tests/cases/trusted-warning-position/postest.ab is added to a copy of
# the standard library (symlinks to the real one) as abla/postest: the library alone may mark a function
# @__abla_trusted_only. Its use of one at line 14, column 27 is the place the warning must name.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cases=$root/tests/cases/trusted-warning-position
out=$root/build/trusted-warning-position
rm -rf "$out"
mkdir -p "$out/stdlib/abla/postest"
for entry in "$root"/stdlib/*; do [[ $(basename "$entry") == abla ]] || ln -s "$entry" "$out/stdlib/"; done
for entry in "$root"/stdlib/abla/*; do ln -s "$entry" "$out/stdlib/abla/"; done
cp "$cases/postest.ab" "$out/stdlib/abla/postest/entry.ab"
ABLA_STDLIB=$out/stdlib "$compiler" build "$cases/main.ab" -o "$out/program" --fast --no-cache > "$out/build.log" 2>&1 ||
    { echo "trusted warning position: the program did not build: $(grep -m3 error "$out/build.log")" >&2; exit 1; }
grep -A2 'warning\[E_SEMANTIC\]: native.trust:posRaw' "$out/build.log" | grep -- '--> .*abla/postest/entry.ab:14:27' > /dev/null ||
    { echo "trusted warning position: not placed at entry.ab:14:27: $(grep -A3 native.trust "$out/build.log")" >&2; exit 1; }
[[ $("$out/program") == 6 ]] || { echo "trusted warning position: the program printed $("$out/program")" >&2; exit 1; }
echo 'trusted warning position: a warn-phase trusted-only warning in a rewritten module names its line in the file'

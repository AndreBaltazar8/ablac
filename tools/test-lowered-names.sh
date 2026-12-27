#!/usr/bin/env bash
# Declarations the built program would name alike (#1318): an extension `fun int.twice` is the function
# extension_int_twice there and a class's method Counter.next is Counter_next, so a function spelled like one, or two
# extensions split differently around `_`, or one shaped like a lambda's name (lambda_<begin>_<end>_<n>__<owner>), were
# silently the same function. Each is refused (symbol.lowered); a private function's and a
# generic instance's names were already (symbol.duplicate); names that only look alike build and give their own results.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cases=$root/tests/cases/lowered-names
out=$root/build/lowered-names
mkdir -p "$out"
fail() { echo "lowered names: $*" >&2; exit 1; }

for refused in extension-free:symbol.lowered:extension_int_twice extension-split:symbol.lowered:extension_Pair_box_size \
    method-free:symbol.lowered:Counter_next lambda-free:symbol.lowered:lambda_32_46_0__main \
    generic-free:symbol.duplicate:pickFirst private-free:symbol.duplicate:privTwice; do
    IFS=: read -r name rule detail <<< "$refused"
    status=0
    "$compiler" build "$cases/$name.ab" -o "$out/$name" --fast --no-cache > "$out/$name.log" 2>&1 || status=$?
    [[ $status != 0 ]] || fail "$name built: $("$out/$name" 2>&1)"
    grep -E "^(error\[E_SEMANTIC\]|detail): $rule:[^ ]*$detail" "$out/$name.log" > /dev/null ||
        fail "$name: no $rule naming $detail: $(grep -m3 error "$out/$name.log")"
done

"$compiler" build "$cases/distinct.ab" -o "$out/distinct" --fast --no-cache > "$out/distinct.log" 2>&1 ||
    fail "distinct did not build: $(grep -m3 error "$out/distinct.log")"
result=$("$root/tools/run-limited.sh" "$out/distinct" 2>&1) || fail "distinct: $result"
[[ $result == "10 1010 1 1000" ]] || fail "distinct printed $result"
echo 'lowered names: a function or extension spelled as another declaration'"'"'s built name is refused; look-alikes keep their own'

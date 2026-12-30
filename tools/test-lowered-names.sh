#!/usr/bin/env bash
# Declarations the built program would name alike (#1318): an extension `fun int.twice` is the function
# extension_int_twice there and a class's method Counter.next is Counter_next, so a function spelled like one, or two
# extensions split differently around `_`, or one shaped like a lambda's name (lambda_<begin>_<end>_<n>__<owner>), were
# silently the same function. Each is refused (symbol.lowered); a private function's and a
# generic instance's names were already (symbol.duplicate); names that only look alike build and give their own results.
set -euo pipefail
unset ABLA_TEST_FAST_BUILDS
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

# A private function's lowered name carries its module. An explicit
# export or storage symbol is always checked by its link name.
refuse_reserved() {
    local name=$1 source=$2
    printf '%s\nfun main {}\n' "$source" >"$out/reserved.ab"
    for mode in check 'build --fast' build; do
        if "$compiler" $mode "$out/reserved.ab" >"$out/reserved.log" 2>&1; then
            fail "$mode accepted $source"
        fi
        grep -Fq "This name is reserved for the compiler. Choose another name." "$out/reserved.log" ||
            { cat "$out/reserved.log" >&2; fail "$mode did not explain $name"; }
        grep -Eq "^  --> .*reserved.ab:${3:-1}:" "$out/reserved.log" || fail "$mode misplaced $name"
    done
}
for name in __bootstrap_globals __bootstrap_globals_0 __bootstrap_globals_live \
    __bootstrap_globals_element_1 __ablaRuntimeProbe __abla_drop_49 __abla_closure_drop_f \
    __abla_lazy_cache_x __abla_inline_block_1 __abla_inline_callback_2 __abla_enum_from_Foo \
    __abla_enum_name_Foo __abla_ct_word_1 __abla_lift_reply_1 __ablaPanicContain __ablaDebugPrintStack; do
    refuse_reserved "$name" "fun $name(): int = 7"
done
refuse_reserved __ablaRuntimeCounter 'val __ablaRuntimeCounter = 7'
refuse_reserved __ablaRuntimeCall '@export("__ablaRuntimeCall") fun callback(): int = 7'
refuse_reserved __bootstrap_globals '@exportChecked("__bootstrap_globals") fun callback(): int = 7'
cat >"$out/private.ab" <<'ABLA'
private fun __bootstrap_globals(): int = 7
fun main: int = __bootstrap_globals()
ABLA
for mode in 'build --fast' build; do
    "$compiler" $mode "$out/private.ab" -o "$out/private"
    status=0
    "$out/private" || status=$?
    [[ $status == 7 ]] || fail "$mode private __bootstrap_globals returned $status"
done
refuse_reserved __ablaRuntimeCell 'import "abla/unsafe/memory/raw"
val cell = nativeInternalSectionBytes("A", "__ablaRuntimeCell", ".a", 1)' 2

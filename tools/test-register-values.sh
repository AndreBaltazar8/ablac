#!/usr/bin/env bash
# Release functions take and return plain objects and strings in registers; other builds use boxes. Both must agree while every
# safe point collects and freed memory is overwritten.
set -euo pipefail
[[ $(uname -s) == Linux ]] || exit 0

compiler=${1:-build/ablac}
project_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
out="$project_root/build/register-values-test"
source="$project_root/tests/cases/bootstrap/register-values.ab"
rm -rf "$out"
mkdir -p "$out"

fail() { echo "register values: $*" >&2; exit 1; }
for profile in release text fast; do
    export ABLA_KEEP_LLVM_TEXT=0
    flags=()
    [[ $profile == release ]] || export ABLA_KEEP_LLVM_TEXT=1
    [[ $profile != fast ]] || flags=(--fast)
    "$compiler" build "$source" --no-cache -o "$out/$profile" "${flags[@]}"
    for stress in 0 1; do
        ABLA_GC_STRESS=$stress ABLA_GC_POISON=$stress "$out/$profile" > "$out/$profile.$stress" ||
            fail "$profile/$stress exited $?: $(cat "$out/$profile.$stress")"
        [[ $(cat "$out/$profile.$stress") == $'total 24540\n26:-2001-1-2002-2-1004-4-5-6\n18-a-!-b-!-9-c-?' ]] ||
            fail "$profile/$stress printed $(cat "$out/$profile.$stress")"
    done
done
[[ -s $out/text.ll && -s $out/fast.ll ]] || fail "no LLVM text kept"
words=$(grep -cE '^define internal (fastcc )?%AblaPayload @' "$out/text.ll" || true)
[[ $words -gt 0 ]] || fail "the release build returns no string in registers"
! grep -qE '^define internal (fastcc )?%AblaPayload @' "$out/fast.ll" || fail "the fast build returns strings in registers"
echo "register values: release and fast builds agree, including under GC stress"

#!/usr/bin/env bash
# Exercise the exact pair available on this runner. The driver must refuse a
# differing opt, a differing LLVM DSO, and a missing plugin before opt can run.
set -euo pipefail
compiler=$(realpath "$1")
opt=$ABLA_RELEASE_PLAN_DEFAULT_OPT
plugin=$ABLA_RELEASE_PLAN_DEFAULT_PLUGIN
driver=${plugin%/*}/abla-release-plan-driver
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cat > "$work/module.ll" <<'IR'
define i32 @a(i32 %x) {
  %v = add i32 %x, 1
  ret i32 %v
}
define i32 @b(i32 %x) {
  %v = mul i32 %x, 2
  %result = call i32 @a(i32 %v)
  ret i32 %result
}
IR
"$opt" '-passes=default<O1>' "$work/module.ll" -o "$work/reference.bc"
"$compiler" --aot-plan "$work/reference.bc" 2
export ABLA_RELEASE_PLAN_FILE="$work/planned.bc.plan" ABLA_RELEASE_PLAN_PARTS=2
"$driver" run "$opt" "$plugin" '-passes=default<O1>,abla-release-plan' "$work/module.ll" -o "$work/planned.bc"
cmp "$work/reference.bc" "$work/planned.bc"
cmp "$work/reference.bc.plan" "$work/planned.bc.plan"

# Appending data to a copy of the loaded DSO preserves its dynamic resolution
# and LLVM version. The driver's content check still rejects the copy.
llvm=$(ldd "$opt" | awk '/^[[:space:]]*libLLVM[.-]/ {print $3}')
mkdir "$work/other"
cp "$llvm" "$work/other/${llvm##*/}"
chmod u+w "$work/other/${llvm##*/}"
printf 'changed bytes' >> "$work/other/${llvm##*/}"
test "$(LD_LIBRARY_PATH="$work/other" "$opt" --version)" = "$("$opt" --version)"
LD_LIBRARY_PATH="$work/other" ldd "$opt" > "$work/shadow.ldd"
grep -F "=> $work/other/${llvm##*/} " "$work/shadow.ldd"
rm "$work/planned.bc" "$work/planned.bc.plan"
if LD_LIBRARY_PATH="$work/other" "$driver" run "$opt" "$plugin" '-passes=abla-release-plan' "$work/module.ll" -o "$work/planned.bc"; then
    echo 'release planner accepted a different LLVM image' >&2
    exit 1
fi
test ! -e "$work/planned.bc" && test ! -e "$work/planned.bc.plan"
if "$driver" run "$opt" "$work/missing.so" '-passes=abla-release-plan' "$work/module.ll" -o "$work/planned.bc"; then
    echo 'release planner accepted a missing plugin' >&2
    exit 1
fi
# A different executable would create this file if the driver ran it.
cat > "$work/opt" <<'OPT'
#!/bin/sh
touch "$ABLA_RELEASE_PLAN_FILE"
OPT
chmod +x "$work/opt"
if "$driver" run "$work/opt" "$plugin"; then
    echo 'release planner accepted a different opt executable' >&2
    exit 1
fi
test ! -e "$work/planned.bc.plan"
echo 'release planner: bitcode and plan identical, absent and mismatched companions refused'

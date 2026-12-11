#!/usr/bin/env bash
# Exercise the exact pair available on this runner. The driver must refuse a
# differing opt, a differing LLVM DSO, and a missing plugin before opt can run.
set -euo pipefail
# The build/ablac launcher finds its payload beside the path used to invoke it.
compiler=$1
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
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

# A copied DSO initially has the expected bytes and gets a verdict for its own
# identity. A warm run must avoid content hashing altogether.
llvm=$(ldd "$opt" | awk '/^[[:space:]]*libLLVM[.-]/ {print $3}')
mkdir "$work/other" "$work/probe"
alternate="$work/other/${llvm##*/}"
cp "$llvm" "$alternate"
chmod u+w "$alternate"
export ABLA_RELEASE_PLAN_CACHE="$work/cache"
export LD_LIBRARY_PATH="$work/other"
ldd "$opt" > "$work/shadow.ldd"
grep -F "=> $alternate " "$work/shadow.ldd"
"$driver" run "$opt" "$plugin" '-passes=default<O1>,abla-release-plan' "$work/module.ll" -o "$work/planned.bc"
test -s "$ABLA_RELEASE_PLAN_CACHE/release-plan-verified-v1"
cat > "$work/probe/sha256sum" <<'PROBE'
#!/bin/sh
touch "$ABLA_TEST_HASH_ATTEMPT"
exit 100
PROBE
chmod +x "$work/probe/sha256sum"
export ABLA_TEST_HASH_ATTEMPT="$work/rehashed"
PATH="$work/probe:$PATH" "$driver" run "$opt" "$plugin" '-passes=default<O1>,abla-release-plan' "$work/module.ll" -o "$work/planned.bc"
test ! -e "$ABLA_TEST_HASH_ATTEMPT"
# Replace the last byte in place without changing the loader's response,
# inode, size or mtime. The ctime change must invalidate the cached verdict.
touch -r "$alternate" "$work/mtime"
identity=$(stat -Lc '%d %i %s %y' "$alternate")
size=$(stat -Lc '%s' "$alternate")
original=$(tail -c 1 "$alternate" | od -An -tu1)
byte=1
if ((original == 1)); then byte=2; fi
printf '%b' "\00$byte" | dd of="$alternate" bs=1 seek="$((size - 1))" conv=notrunc status=none
touch -r "$work/mtime" "$alternate"
test "$(stat -Lc '%d %i %s %y' "$alternate")" = "$identity"
test "$("$opt" --version)" = "$(env -u LD_LIBRARY_PATH "$opt" --version)"
rm "$work/planned.bc" "$work/planned.bc.plan"
if "$driver" run "$opt" "$plugin" '-passes=abla-release-plan' "$work/module.ll" -o "$work/planned.bc"; then
    echo 'release planner accepted a different LLVM image' >&2
    exit 1
fi
test ! -e "$work/planned.bc" && test ! -e "$work/planned.bc.plan"
if PATH="$work/probe:$PATH" "$driver" run "$opt" "$plugin" '-passes=abla-release-plan' "$work/module.ll" -o "$work/planned.bc"; then
    echo 'release planner loaded a previously refused LLVM image' >&2
    exit 1
fi
test ! -e "$ABLA_TEST_HASH_ATTEMPT" && test ! -e "$work/planned.bc"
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
echo 'release planner: bitcode and plan identical, warm verdict avoided hashing, changed DSO and other opt refused'

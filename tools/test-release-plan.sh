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

# The parallel cleanup: the same bitcode whatever the number of processes, every helper inlined, and each name as it was.
cat > "$work/parts.ll" <<'IR'
@table = internal constant [2 x i32] [i32 3, i32 4]
@count = internal global i32 0
@0 = private constant i32 9
@other = alias i32 (i32), ptr @named
define internal i32 @helper(i32 %x) alwaysinline {
  %slot = alloca i32
  store i32 %x, ptr %slot
  %v = load i32, ptr %slot
  %r = add i32 %v, 1
  ret i32 %r
}
define i32 @named(i32 %x) {
  %r = call i32 @helper(i32 %x)
  ret i32 %r
}
IR
for index in 1 2 3 4 5 6 7 8 9 10; do
    cat >> "$work/parts.ll" <<IR
define internal i32 @f$index(i32 %x) noinline {
  %a = call i32 @helper(i32 %x)
  %b = load i32, ptr getelementptr ([2 x i32], ptr @table, i32 0, i32 1)
  %c = load i32, ptr @0
  store i32 %a, ptr @count
  %d = add i32 %a, %b
  %e = add i32 %d, %c
  %f = call i32 @other(i32 %e)
  ret i32 %f
}
define i32 @use$index(i32 %x) {
  %r = call i32 @f$index(i32 %x)
  ret i32 %r
}
IR
done
"$opt" -passes=verify "$work/parts.ll" -o "$work/parts.bc"
export ABLA_RELEASE_PLAN_INPUT="$work/parts.bc"
for jobs in 1 3 8; do
    ABLA_RELEASE_PLAN_JOBS=$jobs "$driver" run "$opt" "$plugin" '-passes=abla-parallel-prepare,verify' "$work/parts.bc" -o "$work/parts.$jobs.bc"
    cmp "$work/parts.1.bc" "$work/parts.$jobs.bc"
done
"$opt" -S -passes=verify "$work/parts.8.bc" -o "$work/parts.out.ll"
[[ $(grep -c '^define internal .*i32 @f[0-9]*(' "$work/parts.out.ll") == 10 ]]
[[ $(grep -c '^define .*i32 @use[0-9]*(' "$work/parts.out.ll") == 10 ]]
# Only @named, which an alias names, keeps its call: it stays for opt.
[[ $(grep -c 'call i32 @helper' "$work/parts.out.ll") == 1 ]]
grep -q '^@table = internal' "$work/parts.out.ll"
grep -q '^@count = internal global' "$work/parts.out.ll"
grep -q '^@other = alias' "$work/parts.out.ll"
# opt's own work on it ends the same as without the cleanup: each @f adds 14 before the call that the alias hides.
"$opt" -S '-passes=default<O2>' "$work/parts.8.bc" -o "$work/parts.o2.ll"
"$opt" -S '-passes=default<O2>' "$work/parts.bc" -o "$work/parts.o2.reference.ll"
[[ $(grep -c 'add i32 %.*, 14$' "$work/parts.o2.ll") == $(grep -c 'add i32 %.*, 14$' "$work/parts.o2.reference.ll") ]]
grep -q 'add i32 %.*, 14$' "$work/parts.o2.ll"
# A part that can't be made ends the build. The processes fail first, and then opt itself.
if ABLA_RELEASE_PLAN_INPUT="$work/missing.bc" ABLA_RELEASE_PLAN_JOBS=8 "$driver" run "$opt" "$plugin" '-passes=abla-parallel-prepare' \
    "$work/parts.bc" -o "$work/parts.missing.bc" 2> "$work/parts.missing.log"; then
    echo 'the parallel cleanup went on without a part' >&2
    exit 1
fi
grep -q 'cannot prepare the module in parts' "$work/parts.missing.log"
[[ -z $(find "$work" -name '*.part[0-9]') ]]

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

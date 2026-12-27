#!/usr/bin/env bash
# Run in the release workflow's unpacked smoke toolchain. Move only the plugin,
# leaving its manifest and driver present to exercise the runtime fallback.
set -euo pipefail
toolchain=$(realpath "$1")
source=$(realpath "$2")
bin="$toolchain/bin"
plugin="$bin/abla-release-plan.so"
if [[ ${ABLA_REQUIRE_PACKAGED_PLANNER:-0} == 1 ]]; then
    for part in "$plugin" "$plugin.llvm" "$bin/abla-release-plan-driver"; do
        if [[ ! -s $part ]]; then
            echo "release planner: missing or empty required file: $part" >&2
            exit 1
        fi
    done
elif [[ ! -e $plugin ]]; then
    test ! -e "$plugin.llvm"
    test ! -e "$bin/abla-release-plan-driver"
    echo 'release planner: pinned toolchain has no companion; normal smoke uses the fallback'
    exit 0
fi
work=$(mktemp -d)
cleanup() {
    if [[ -f $work/abla-release-plan.so ]]; then mv "$work/abla-release-plan.so" "$plugin"; fi
    if [[ -f $work/driver ]]; then mv "$work/driver" "$bin/abla-release-plan-driver"; fi
    rm -rf -- "$work"
}
trap cleanup EXIT
unset ABLA_RELEASE_PLAN_PLUGIN ABLA_RELEASE_PLAN_DEFAULT_PLUGIN ABLA_RELEASE_PLAN_DEFAULT_OPT ABLA_LLVM_TOOLS ABLA_STDLIB
export ABLA_CACHE_DIR="$work/cache"
"$bin/abla-release-plan-driver" check "$bin/opt" "$plugin"
mv "$bin/abla-release-plan-driver" "$work/driver"
export ABLA_TEST_PLAN_DRIVER="$work/driver" ABLA_TEST_PLAN_USE="$work/used"
cat > "$bin/abla-release-plan-driver" <<'DRIVER'
#!/bin/sh
set -eu
"$ABLA_TEST_PLAN_DRIVER" "$@"
[ "$1" != run ] || test -s "$ABLA_RELEASE_PLAN_FILE"
printf '%s\n' "$1" >> "$ABLA_TEST_PLAN_USE"
DRIVER
chmod +x "$bin/abla-release-plan-driver"
"$bin/ablac" build "$source" --no-cache -o "$work/with"
grep -Fxq run "$ABLA_TEST_PLAN_USE"
test -s "$ABLA_CACHE_DIR/release-plan-verified-v1"
mv "$plugin" "$work/abla-release-plan.so"
"$bin/ablac" build "$source" --no-cache -o "$work/without"
cmp "$work/with.o" "$work/without.o"
cmp "$work/with" "$work/without"
test "$(grep -Fxc run "$ABLA_TEST_PLAN_USE")" = 1
echo 'release planner: one plugin run, verified cache, identical object and executable with the plugin removed'

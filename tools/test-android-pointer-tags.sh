#!/usr/bin/env bash
# TBI guest executes production hosted runtime; no tag-stripping load shim.
set -euo pipefail
# The released descriptor guard deliberately traps in the negative control.
ulimit -S -c 0
compiler=${1:-build/ablac}
[[ $compiler == /* ]] || compiler="$PWD/$compiler"
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
sysroot=${ABLA_SYSROOT:-$root}
cd "$root"
source "$root/tools/aarch64-test-runner.sh"
# These stop the test here, before it prepares anything, with "setup failed" and status 2: a compiler path that is not
# a regular executable file; an ABLA_AARCH64_RUN holding a `/` that is not one; or, with ABLA_AARCH64_RUN empty or not
# set, no qemu-aarch64 found. ABLA_AARCH64_RUN without a `/` is not checked. Nothing checks that a compiler or
# emulator works: one that passes these and doesn't work fails as before. Other commands can exit 2 too: the message
# names a setup failure. The fixed text prints no case line; a path in it is printed as given.
# Known limits of the check on a value with a `/`: (a) it has to be a regular executable file when it is checked, before
# preparation: one created later, or that only later becomes a regular executable file, counts as missing; (b) a shell
# function whose name contains `/` is not an installed runner and can be refused, whether it is exported or not, if bash
# has loaded one; (c) bash's -f and -x, when checked, decide that it is an executable file: if either fails it is
# refused, even if the system could still run it.
[[ -f $compiler && -x $compiler ]] ||
    { echo "tagged pointers: setup failed: no executable compiler file at $compiler" >&2; exit 2; }
if [[ $abla_aarch64_hook == */* ]]; then
    [[ -f $abla_aarch64_hook && -x $abla_aarch64_hook ]] ||
        { echo "tagged pointers: setup failed: ABLA_AARCH64_RUN is not an executable file: $abla_aarch64_hook" >&2; exit 2; }
elif ! aarch64_runner_available; then
    echo 'tagged pointers: setup failed: no AArch64 emulator: qemu-aarch64 not found and ABLA_AARCH64_RUN is empty or not set' >&2
    exit 2
fi
out=${ABLA_TAGGED_POINTERS_OUT:-$root/build/android-pointer-tags}
mkdir -p "$out"
bash tests/cases/android-pointer-tags/prepare.sh "$root" "$sysroot" "$out"
failures=0
run_case() {
    local name=$1 expected=$2 status=0
    shift 2
    "$@" > "$out/$name.log" 2>&1 || status=$?
    if [[ $status != "$expected" ]]; then
        echo "tagged pointers: FAIL $name: exit $status" >&2
        cat "$out/$name.log" >&2
        failures=$((failures + 1))
    else
        echo "tagged pointers: ok $name (exit $status)"
    fi
}
for profile in release fast; do
    flag=()
    [[ $profile == fast ]] && flag=(--fast)
    # The fixture imports the runtime's host platform file by its path: a library test, so --stdlib-internals.
    "$compiler" build "$out/$profile-build.ab" -o "$out/$profile-driver" --fast --no-cache --stdlib-internals
    for entry in values pages descriptor rsa bad_free bad_realloc; do
        llvm-mc -triple aarch64-linux-gnu -filetype=obj "$out/$entry-start.s" -o "$out/$entry-start.o"
        ld.lld -static --no-pie -z notext "$out/$profile.o" "$out/$entry-start.o" -o "$out/$entry-$profile"
        expected=0
        [[ $entry == bad_* ]] && expected=66
        run_case "$entry-$profile" "$expected" aarch64_run --timeout 60 --cpu max -- "$out/$entry-$profile"
    done
done
[[ $failures == 0 ]] || { echo "tagged pointers: $failures cases failed" >&2; exit 1; }
echo 'tagged pointers: release/fast, TBI loads/GC/page keys/sort/descriptors/RSA and original-tag free passed'

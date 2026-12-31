#!/usr/bin/env bash
set -euo pipefail
# A build that fails after its module is written leaves the module (`.ll`) beside the output, as builds did before they
# worked in a directory of their own, and nothing of the directory: a Mach-O build away from a Mac stops at the link for
# want of an SDK (E_MACOS_SDK), after the module was written, and tools/test-macho-section.sh, tools/test-coverage.sh and
# tools/test-project-path-symbols.sh read that module.
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/build/build-failed-link"
rm -rf "$out"
mkdir -p "$out"
cd "$out"
printf 'fun main: int = 0\n' > main.ab
fail() { echo "build failed link: $1" >&2; exit 1; }
if [[ $(uname -s) == Darwin ]]; then echo 'build failed link: skipped on a Mac (its link has an SDK)'; exit 0; fi
status=0
env -u ABLA_MACOS_SDK "$compiler" build main.ab -o app --no-cache --target arm64-macos > build.log 2>&1 || status=$?
[[ $status == 1 ]] || fail "missing SDK returned $status"
grep -q 'E_MACOS_SDK' build.log || fail "no E_MACOS_SDK: $(head -3 build.log)"
[[ -s app.ll ]] || fail "the failed build left no module (app.ll): $(ls)"
grep -qa 'arm64-apple-macosx' app.ll || fail "app.ll is not the macOS module"
[[ -z $(compgen -G "app.tmp.*") ]] || fail "the failed build left its directory: $(compgen -G 'app.tmp.*')"
echo 'build failed link: a build that fails at the link leaves its module beside the output and no directory'

status=0
env -u ABLA_MACOS_SDK "$compiler" build main.ab --target arm64-macos --emit object -o hosted.o > object.log 2>&1 || status=$?
[[ $status == 1 ]] || fail "expected missing SDK for a hosted object, got $status"
grep -F 'even with `--emit object`' object.log >/dev/null || fail "no object help"
grep -F 'freestanding code without the runtime' object.log >/dev/null || fail "no freestanding qualification"
printf '@export("rebate")\nfun rebate(cents: int): int = cents / 10\n' > rebate.ab
env -u ABLA_MACOS_SDK "$compiler" build rebate.ab --target-triple arm64-apple-macosx11.0 \
    --object-format macho --emit object -o rebate.o
[[ -s rebate.o ]] || fail "no freestanding object"

# The object writer and JIT use these values internally too. A program
# that actually starts owns its status.
cat > status.ab <<'AB'
import "abla/process/arguments"
import "abla/io"
fun main: int {
    println("started")
    if (processArgument(0) == "jit") 125 else 168
}
AB
for mode in '' --fast --built --release; do
    status=0
    expected=125
    arg=jit
    if [[ $mode == --fast || $mode == --built ]]; then arg=object; expected=168; fi
    "$compiler" run $mode status.ab -- "$arg" >out 2>err || status=$?
    [[ $status == "$expected" && $(cat out) == started && ! -s err ]] || fail "program status $mode $status"
done

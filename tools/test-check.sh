#!/usr/bin/env bash
# Compare diagnostics in independent processes, then exercise the shared cache.
set -euo pipefail
compiler=${1:-build/ablac}
[[ $compiler == /* || $compiler != */* ]] || compiler="$PWD/$compiler"
root=$(cd "$(dirname "$0")/.." && pwd)
export ABLA_SYSROOT=$root
unset ABLA_TEST_FAST_BUILDS
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/src"
cd "$work/src"
export ABLA_CACHE_DIR="$work/cache"
compare() {
    local expected=$1 built=0 checked=0
    shift
    "$compiler" check --offline --no-cache "$@" >../check.out 2>../check.err || checked=$?
    "$compiler" build --offline --no-cache "$@" -o "$work/program" >../build.out 2>../build.err || built=$?
    if [[ $built != "$checked" || ($expected == ok && $built != 0) || ($expected == error && $built == 0) ]]; then
        echo "build $built, check $checked for $*" >&2
        cat ../build.err ../check.err >&2
        exit 1
    fi
    diff -u ../build.out ../check.out
    sed 's/^Check failed: /Build failed: /' ../check.err >../comparable.err
    diff -u ../build.err ../comparable.err
}
printf 'fun main: int = 0\n' > main.ab
compare ok main.ab
test ! -s ../check.out
test ! -s ../check.err
printf 'fun unused(): int = "wrong"\nfun main: int = 0\n' > bad.ab
compare error bad.ab
grep -q "^Check failed: " ../check.err
grep -q "^Build failed: " ../build.err
# Compare the legacy renderer too. Granted filesystem operations are immediate.
legacy=--diagnostic-format=legacy
for mode in build check; do
    status=0
    "$compiler" "$legacy" "$mode" bad.ab --offline --no-cache 2>"../$mode.legacy" || status=$?
    test "$status" = 1
done
cmp ../build.legacy ../check.legacy
mkdir staged
cp "$root/tests/cases/compile-time-files/"{abla.toml,publish.ab} staged/
(
    cd staged
    "$compiler" check publish.ab --offline --no-cache
    test -d build/compile-time-files/publish/made
    test ! -f build/abla-out
)
printf 'fun helper(): int = 1\n' > library.ab
compare error library.ab
compare error "$root/tests/cases/compile-eval-map-targets/fail.ab"
grep -q 'catalog key missing' ../check.err
printf 'import "abla/io"\nfun main { println("hello") }\n' > hosted.ab
compare error hosted.ab --target x86_64-windows-freestanding
mkdir broken
printf 'name = "broken"\nversion = "0.1.0"\nentry = "absent.ab"\n' > broken/abla.toml
compare error --project broken
printf 'import "library.ab"\nfun main: int = 0\n' > warn.ab
compare ok warn.ab
grep -q W_UNUSED_IMPORT ../check.err
compare ok warn.ab --no-warn-unused-imports
test ! -s ../check.err
for option in -o --emit --sidecar --debug --fast --visibility-report; do
    status=0
    "$compiler" check main.ab "$option" >../out 2>../err || status=$?
    test "$status" = 2
    grep -Fq -- "$option" ../err
done
# Code generation for these goes through separate tools or keeps an object. A check
# starts none of them and leaves no record that a build could take as its own.
for target in x86_64-linux aarch64-linux riscv64-linux x86_64-windows arm64-macos wasm32-wasi; do
    "$compiler" check main.ab --offline --target "$target" --cache-dir "$work/targets" >../out 2>&1 ||
        { echo "check failed for $target" >&2; cat ../out >&2; exit 1; }
    test ! -s ../out
done
"$compiler" check "$root/tests/cases/compiler-bitcode/prune.ab" --offline --cache-dir "$work/targets" >../out 2>&1 ||
    { echo 'check failed for a program that links LLVM' >&2; cat ../out >&2; exit 1; }
test -d ../targets
test -z "$(find ../targets -name 'native-*.source' -print -quit)"
# No link is attempted by check.
if [[ $(uname -s) == Linux ]]; then
    env -u ABLA_MACOS_SDK "$compiler" check main.ab --target arm64-macos --no-cache
    if env -u ABLA_MACOS_SDK "$compiler" build main.ab --target arm64-macos --no-cache -o "$work/mac" 2>../err; then exit 1; fi
    grep -q E_MACOS_SDK ../err
fi
printf 'name = "check-demo"\nversion = "0.1.0"\nentry = "warn.ab"\n' > abla.toml
find . -print | sort >../before
"$compiler" check --offline --cache-dir "$work/shared" 2>../cold
grep -q W_UNUSED_IMPORT ../cold
test -z "$(find ../shared -name 'native-*.source' -print -quit)"
test -z "$(find ../shared -name '*.checked' -print -quit)"
"$compiler" build --offline --project . -o "$work/app" --cache-dir "$work/shared" 2>../built
test -x ../app
cmp ../cold ../built
ABLA_COMPILER_MEMORY_TRACE=1 "$compiler" check --offline --project . --cache-dir "$work/shared" 2>../hit
if grep -q 'frontend.parse.begin' ../hit; then echo 'check missed the built entry' >&2; exit 1; fi
grep -q W_UNUSED_IMPORT ../hit
"$compiler" check --offline --project . --cache-dir "$work/shared" 2>../warm
cmp ../cold ../warm
find . -print | sort >../after
diff -u ../before ../after
# A silent check can answer only another check. Change just one imported byte
# while keeping the file length and all callers the same.
(
    mkdir "$work/records"
    cd "$work/records"
    export ABLA_CACHE_DIR="$work/silent"
    printf 'import "dep.ab"\nfun main: int = value()\n' > main.ab
    printf 'fun value(): int = 1\n' > dep.ab
    "$compiler" check --offline main.ab >out 2>err
    test ! -s out && test ! -s err
    record=$(find "$ABLA_CACHE_DIR" -name '*.checked' -print -quit)
    test -n "$record"
    ABLA_COMPILER_MEMORY_TRACE=1 "$compiler" check --offline main.ab 2>hit
    if grep -q 'frontend.parse.begin' hit; then echo 'silent check missed' >&2; exit 1; fi
    printf 'fun value(): int = x\n' > dep.ab
    if "$compiler" check --offline main.ab 2>err; then echo 'stale check after import change' >&2; exit 1; fi
    grep -q 'dep.ab' err
    printf 'fun value(): int = 1\n' > dep.ab
    cp "$record" original
    for damage in truncated corrupt; do
        if [[ $damage == truncated ]]; then head -c 10 original >"$record"
        else cp original "$record"; printf '?' | dd of="$record" bs=1 seek=1 conv=notrunc status=none; fi
        ABLA_COMPILER_MEMORY_TRACE=1 "$compiler" check --offline main.ab 2>miss
        grep -q 'frontend.parse.begin' miss
        cp original "$record"
    done
    ABLA_COMPILER_MEMORY_TRACE=1 "$compiler" build --offline main.ab -o app 2>build.log
    grep -q 'frontend.parse.begin' build.log
    test -x app
    # Compile-time output has no grant. In either tier it must occur each time.
    cat > print.ab <<'AB'
import "abla/io"
fun say(): int {
    println("during check")
    1
}
fun main: int = #say()
AB
    for tier in interp jit; do
        for pass in 1 2; do
            ABLA_COMPILE_EVAL=$tier "$compiler" check --offline print.ab --cache-dir "$work/output" >out
            grep -qx 'during check' out
        done
    done
    test -z "$(find "$work/output" -name '*.checked' -print -quit)"
    cp "$root/tests/cases/compile-time-files/"{abla.toml,read-input.ab,publish.ab} .
    mkdir -p build/compile-time-files
    printf 'abc' > build/compile-time-files/input.txt
    export ABLA_CACHE_DIR="$work/reads"
    "$compiler" check --offline read-input.ab
    ABLA_COMPILER_MEMORY_TRACE=1 "$compiler" check --offline read-input.ab 2>hit
    if grep -q 'frontend.parse.begin' hit; then echo 'unchanged read missed' >&2; exit 1; fi
    printf 'xyz' > build/compile-time-files/input.txt
    ABLA_COMPILER_MEMORY_TRACE=1 "$compiler" check --offline read-input.ab 2>miss
    grep -q 'frontend.parse.begin' miss
    "$compiler" check --offline publish.ab --cache-dir "$work/writes"
    test -z "$(find "$work/writes" -name '*.checked' -print -quit)"
)
echo 'check agrees with build through lowering, replays warnings and leaves no output'

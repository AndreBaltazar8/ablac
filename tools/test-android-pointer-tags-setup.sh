#!/usr/bin/env bash
# The setup of tools/test-android-pointer-tags.sh, over small made-up files, with no compiler, seed, emulator, device or
# network of its own. In the cases it has, a failure that the test script or tests/cases/android-pointer-tags/prepare.sh
# labels "setup failed" exits 2, with its line on standard error and nothing on standard output; where a file that grep
# is to read is missing, grep can print first, which no case covers. It also checks that a compiler and a runner that
# pass the checks get through. Those checks are only: a compiler, and a runner given as a path, is a regular executable
# file; with no runner set, qemu-aarch64 is found. A runner given by name is not checked. Nothing here shows that a
# compiler or an emulator works: the stand-in compiler fails, so the stand-in emulators never run. With the scripts
# under test as they are, it runs bash, ordinary file and text tools and the stand-in compiler. It takes the suite's
# compiler argument and doesn't use it. Needs bash 3.2 or later.
# It clears BASH_ENV, BASH_COMPAT, CDPATH, GREP_OPTIONS, QUOTING_STYLE and the three ABLA variables, which can't
# affect what ran before its first line. Once its folder is checked it sets TMPDIR to that folder for what it runs.
# Not handled: other inherited settings (noclobber and noexec among them), startup code, exported functions, what PATH
# names, a TMPDIR holding a colon or on a noexec file system, and a bash path that a #! line can't hold. Some of these
# could make it pass wrongly or write outside its folder.
set -euo pipefail
unset BASH_ENV BASH_COMPAT CDPATH GREP_OPTIONS QUOTING_STYLE ABLA_AARCH64_RUN ABLA_SYSROOT ABLA_TAGGED_POINTERS_OUT
export LC_ALL=C
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)

# The test's own folder. Unless what mktemp gave checks out as one folder of the expected name, with an absolute path,
# nothing more is written and nothing is removed.
no_folder() { echo 'android pointer-tags setup: mktemp did not give one folder to work in' >&2; exit 1; }
made=$(mktemp -d "${TMPDIR:-/tmp}/android-setup.XXXXXX") || no_folder
[[ -n $made && $made != *$'\n'* && -d $made && ! -L $made ]] || no_folder
work=$(cd -- "$made" && pwd) || no_folder
[[ $work == /* && $work != *$'\n'* && $work -ef $made && ${work##*/} == android-setup.?????? ]] || no_folder
readonly work
trap 'rm -rf -- "$work"' EXIT
export TMPDIR="$work"

failures=0
cases=0
before=0
fail_case() { echo "android pointer-tags setup: FAIL $1" >&2; failures=$((failures + 1)); }
begin_case() { cases=$((cases + 1)); before=$failures; }
# end_case NAME DETAIL: says ok only when none of the case's checks failed.
end_case() { [[ $failures != "$before" ]] || echo "android pointer-tags setup: ok $1: $2"; }

PLACE='import "@HOST_PLATFORM@"'
CALL='    bl simd_checks'
BEGIN='// BEGIN RSA SECRET BIGNUM PRIMITIVES'
END_MARK='// END RSA SECRET BIGNUM PRIMITIVES'
READY='tagged pointer fixture: real RSA helpers + A64 tagged allocator generated'
# The two build drivers a successful preparation writes, written out here in full, each with its last newline.
RELEASE_DRIVER='import "abla/build"
import "abla/compiler"
#compilerGrant("filesystem.write")
compile fun taggedObject(): bool {
    val target = defineTarget("tagged-arm64", "aarch64-unknown-linux-gnu", "elf", "none", "none", false, false)
    target && buildProgram("tagged-pointers", "fixture.ab", "release.o", "tagged-arm64", "object", false, false)
}
val built = #taggedObject()
fun main: int = if (built) 0 else 1
'
FAST_DRIVER='import "abla/build"
import "abla/compiler"
#compilerGrant("filesystem.write")
compile fun taggedObject(): bool {
    val target = defineTarget("tagged-arm64", "aarch64-unknown-linux-gnu", "elf", "none", "none", false, false)
    target && buildProgram("tagged-pointers", "fixture.ab", "fast.o", "tagged-arm64", "object", true, false)
}
val built = #taggedObject()
fun main: int = if (built) 0 else 1
'

# tree DIR MAIN START [AWK]: stand-ins for the files prepare.sh reads in a repository; AWK stands in for tagged.awk,
# which makes the generated start file from START, and by default copies it. The two build driver inputs are the real ones.
COPY='{ print }'
tree() {
    mkdir -p "$1/tests/cases/android-pointer-tags" "$1/tests/cases/simd"
    printf '%s\n' "$2" > "$1/tests/cases/android-pointer-tags/main.ab"
    printf '%s\n' "${4:-$COPY}" > "$1/tests/cases/android-pointer-tags/tagged.awk"
    printf '%s\n' "$3" > "$1/tests/cases/simd/aarch64-start.s"
    cp "$root/tests/cases/android-pointer-tags/release-build.ab.in" \
        "$root/tests/cases/android-pointer-tags/fast-build.ab.in" "$1/tests/cases/android-pointer-tags/"
}
# The made-up repository holds copies of the two scripts under test and of the runner they source.
repo=$work/repo
# Here the call is only in the generated start file, so a check that read START instead would refuse it.
tree "$repo" "$PLACE" '    @CALL@' '{ sub(/@CALL@/, "bl simd_checks"); print }'
mkdir -p "$repo/tools"
cp "$root/tools/test-android-pointer-tags.sh" "$root/tools/aarch64-test-runner.sh" "$repo/tools/"
cp "$root/tests/cases/android-pointer-tags/prepare.sh" "$repo/tests/cases/android-pointer-tags/"
tree "$work/no-placeholder" 'import "abla/memory"' "$CALL"
tree "$work/two-placeholders" "$PLACE"$'\n'"$PLACE" "$CALL"
tree "$work/unquoted-placeholder" 'import @HOST_PLATFORM@' "$CALL"
tree "$work/opening-quote-only" 'import "@HOST_PLATFORM@' "$CALL"
tree "$work/closing-quote-only" 'import @HOST_PLATFORM@"' "$CALL"
tree "$work/no-call" "$PLACE" '    ret'
tree "$work/two-calls" "$PLACE" "$CALL"$'\n'"$CALL"
tree "$work/longer-call" "$PLACE" "${CALL}_more"
tree "$work/prefixed-call" "$PLACE" "entry:$CALL"
# The call is only in START: the generated file has none.
tree "$work/call-not-generated" "$PLACE" "$CALL" '{ sub(/bl simd_checks/, "ret"); print }'
# One driver input missing in each; every earlier step can succeed.
for profile in release fast; do
    tree "$work/no-$profile-input" "$PLACE" "$CALL"
    rm "$work/no-$profile-input/tests/cases/android-pointer-tags/$profile-build.ab.in"
done

# library NAME: a made-up library with all that prepare.sh needs. Its core.ab defines nothing: prepare.sh takes any.
library() {
    local lib=$work/$1/stdlib/abla
    mkdir -p "$lib/crypto/bignum" "$lib/crypto/rsa" "$lib/runtime/platform"
    printf '// made-up core in %s\n' "$1" > "$lib/crypto/bignum/core.ab"
    printf '%s\n%s\n' "$BEGIN" "$END_MARK" > "$lib/crypto/rsa/entry.ab"
    printf '// made-up host file\n' > "$lib/runtime/platform/host.ab"
}
# markers NAME LINE...: a library whose RSA file holds exactly those lines.
markers() {
    local name=$1
    shift
    library "$name"
    printf '%s\n' "$@" > "$work/$name/stdlib/abla/crypto/rsa/entry.ab"
}
library whole
# core.ab missing, with an entry.ab beside it that holds an engine: not a substitute.
library no-core
rm "$work/no-core/stdlib/abla/crypto/bignum/core.ab"
printf 'trusted fun bnAllocate(words: int): int {\n' > "$work/no-core/stdlib/abla/crypto/bignum/entry.ab"
library core-directory
rm "$work/core-directory/stdlib/abla/crypto/bignum/core.ab"
mkdir "$work/core-directory/stdlib/abla/crypto/bignum/core.ab"
markers no-begin "$END_MARK"
markers no-end "$BEGIN"
markers two-begins "$BEGIN" "$BEGIN" "$END_MARK"
markers two-ends "$BEGIN" "$END_MARK" "$END_MARK"
markers longer-begin "$BEGIN (more)" "$END_MARK"
markers longer-end "$BEGIN" "$END_MARK (more)"
markers prefixed-begin "more $BEGIN" "$END_MARK"
markers prefixed-end "$BEGIN" "more $END_MARK"
library no-host
rm "$work/no-host/stdlib/abla/runtime/platform/host.ab"
library host-directory
rm "$work/host-directory/stdlib/abla/runtime/platform/host.ab"
mkdir "$work/host-directory/stdlib/abla/runtime/platform/host.ab"
printf 'not a library\n' > "$work/root-is-a-file"

# outcome: sets printed and said to what the last child wrote on standard output and standard error.
outcome() {
    printed=$(< "$work/stdout")
    said=$(< "$work/stderr")
}
# prepare ROOT SYSROOT OUTPUT: runs prepare.sh into a fresh OUTPUT, which is inside this test's folder; sets status.
prepare() {
    [[ $3 == "$work"/* ]] || { echo "android pointer-tags setup: $3 is not in the test's folder" >&2; exit 1; }
    rm -rf -- "$3"
    status=0
    "$BASH" "$repo/tests/cases/android-pointer-tags/prepare.sh" "$1" "$2" "$3" \
        > "$work/stdout" 2> "$work/stderr" || status=$?
    outcome
}
# left DIR: the names in DIR on one line, or "absent".
left() {
    local names
    if [[ ! -e $1 ]]; then
        echo absent
        return 0
    fi
    names=$(ls -A "$1")
    echo "${names//$'\n'/ }"
}
# expect_left NAME DIR NAMES
expect_left() {
    local found
    found=$(left "$2")
    [[ $found == "$3" ]] || fail_case "$1: left [$found] in $2, expected [$3]"
}
# is_setup_failure NAME MESSAGE: status 2, nothing on standard output, and on standard error only the setup line.
is_setup_failure() {
    [[ $status == 2 ]] || fail_case "$1: status $status, expected 2: $said"
    [[ -z $printed ]] || fail_case "$1: wrote on standard output: $printed"
    [[ $said == "tagged pointers: setup failed: $2" ]] || fail_case "$1: standard error is [$said]"
}
# refuses NAME ROOT SYSROOT OUTPUT MESSAGE LEFT: a setup failure that leaves exactly the names LEFT in OUTPUT.
refuses() {
    begin_case
    prepare "$2" "$3" "$4"
    is_setup_failure "$1" "$5"
    expect_left "$1" "$4" "$6"
    end_case "$1" 'setup failure, status 2'
}

# The names there when a check stops: the project file; with the engine; with the fixture, the drivers and the
# generated start file. With the output outside the root, the fixture is the only addition to the first two. Then the
# names after a whole preparation. Only names are compared here.
early='abla.toml'
copied='abla.toml bignum-core.ab'
late='abla.toml bignum-core.ab fast-build.ab fixture.ab release-build.ab tagged-base.s'
whole='abla.toml bad_free-start.s bad_realloc-start.s bignum-core.ab descriptor-start.s fast-build.ab fixture.ab pages-start.s release-build.ab rsa-start.s values-start.s'
out=$repo/out

# A whole library: status 0 and the engine is its core.ab, whatever that file holds.
begin_case
prepare "$repo" "$work/whole" "$out"
[[ $status == 0 ]] || fail_case "a whole library: prepare status $status: $said"
[[ $printed == "$READY" ]] || fail_case "a whole library: standard output is [$printed]"
[[ -z $said ]] || fail_case "a whole library: standard error is [$said]"
cmp -s "$out/bignum-core.ab" "$work/whole/stdlib/abla/crypto/bignum/core.ab" ||
    fail_case 'a whole library: the engine is not its core.ab'
expect_left 'a whole library' "$out" "$whole"
printf '%s' "$RELEASE_DRIVER" > "$work/expected-driver"
cmp -s "$out/release-build.ab" "$work/expected-driver" || fail_case 'a whole library: the release driver differs'
printf '%s' "$FAST_DRIVER" > "$work/expected-driver"
cmp -s "$out/fast-build.ab" "$work/expected-driver" || fail_case 'a whole library: the fast driver differs'
end_case 'a whole library' 'prepare status 0'

refuses 'no library root' "$repo" "$work/missing" "$out" "no library root at $work/missing" absent
refuses 'a file as the library root' "$repo" "$work/root-is-a-file" "$out" "no library root at $work/root-is-a-file" absent
for lib in no-core core-directory; do
    refuses "$lib" "$repo" "$work/$lib" "$out" "no $work/$lib/stdlib/abla/crypto/bignum/core.ab" "$early"
done
for lib in no-begin no-end two-begins two-ends longer-begin longer-end prefixed-begin prefixed-end; do
    refuses "$lib" "$repo" "$work/$lib" "$out" \
        "each RSA primitive marker must be exactly one line of $work/$lib/stdlib/abla/crypto/rsa/entry.ab" "$copied"
done
for lib in no-host host-directory; do
    refuses "$lib" "$repo" "$work/$lib" "$out" "no $work/$lib/stdlib/abla/runtime/platform/host.ab" "$copied"
done
for made_tree in no-placeholder two-placeholders unquoted-placeholder opening-quote-only closing-quote-only; do
    refuses "$made_tree" "$work/$made_tree" "$work/whole" "$work/$made_tree/out" \
        'main.ab must hold "@HOST_PLATFORM@", quotes included, on exactly one line' "$copied"
done
# An output beside the repository whose path starts with the repository's, still inside this test's folder.
refuses 'an output outside the root' "$repo" "$work/whole" "$work/repo-outside" \
    "$work/repo-outside is not under $repo" 'abla.toml bignum-core.ab fixture.ab'
for made_tree in no-call two-calls longer-call prefixed-call call-not-generated; do
    refuses "$made_tree" "$work/$made_tree" "$work/whole" "$work/$made_tree/out" \
        'the generated start file must call simd_checks on exactly one line' "$late"
done

# no_input PROFILE LEFT: with that profile's driver input missing, preparation stops at the cat that reads it: cat's
# status 1, no "setup failed", nothing on standard output, and only LEFT: its driver made but empty, and nothing from a
# later step. cat's own message is not compared. With the fast input missing, the release driver written before is whole.
no_input() {
    local made_tree=$work/no-$1-input
    begin_case
    prepare "$made_tree" "$work/whole" "$made_tree/out"
    [[ $status == 1 ]] || fail_case "no $1 input: status $status, expected cat's 1: $said"
    [[ -z $printed ]] || fail_case "no $1 input: wrote on standard output: $printed"
    [[ $said != *'setup failed'* ]] || fail_case "no $1 input: called a setup failure: $said"
    expect_left "no $1 input" "$made_tree/out" "$2"
    [[ -f $made_tree/out/$1-build.ab && ! -s $made_tree/out/$1-build.ab ]] ||
        fail_case "no $1 input: its driver is not there and empty"
    if [[ $1 == fast ]]; then
        printf '%s' "$RELEASE_DRIVER" > "$work/expected-driver"
        cmp -s "$made_tree/out/release-build.ab" "$work/expected-driver" ||
            fail_case 'no fast input: the release driver written before it differs'
    fi
    end_case "no $1 input" 'status 1 at its cat'
}
no_input release 'abla.toml bignum-core.ab fixture.ab release-build.ab'
no_input fast 'abla.toml bignum-core.ab fast-build.ab fixture.ab release-build.ab'

# Stand-ins that only note that they ran: the compiler fails with 7, an emulator with 9.
ran=$work/compiler-ran
ran_emulator=$work/emulator-ran
printf '#!%s\n: > %q\nexit 7\n' "$BASH" "$ran" > "$work/compiler"
printf '#!%s\n: > %q\nexit 9\n' "$BASH" "$ran_emulator" > "$work/runner"
mkdir -p "$work/qemu-bin" "$work/tools-bin"
cp "$work/runner" "$work/qemu-bin/qemu-aarch64"
chmod +x "$work/compiler" "$work/runner" "$work/qemu-bin/qemu-aarch64"
printf 'not a program\n' > "$work/plain-file"
# All the two scripts under test use up to the compiler, and so no emulator, assembler or linker.
ln -s "$BASH" "$work/tools-bin/bash"
for tool in dirname mkdir cp rm cat grep awk sed; do
    ln -s "$(command -v "$tool")" "$work/tools-bin/$tool"
done
tools=$work/tools-bin
output=$repo/build/android-pointer-tags

# script PATH-VALUE HOOK COMPILER SYSROOT: runs the made-up repository's copy of the test; sets status. HOOK "unset"
# leaves ABLA_AARCH64_RUN not set at all.
script() {
    rm -rf -- "$repo/build"
    rm -f -- "$ran" "$ran_emulator"
    status=0
    if [[ $2 == unset ]]; then
        PATH=$1 ABLA_SYSROOT=$4 "$BASH" "$repo/tools/test-android-pointer-tags.sh" "$3" \
            > "$work/stdout" 2> "$work/stderr" || status=$?
    else
        PATH=$1 ABLA_AARCH64_RUN=$2 ABLA_SYSROOT=$4 "$BASH" "$repo/tools/test-android-pointer-tags.sh" "$3" \
            > "$work/stdout" 2> "$work/stderr" || status=$?
    fi
    outcome
}
nothing_started() {
    [[ ! -e $ran ]] || fail_case "$1: the compiler ran"
    [[ ! -e $ran_emulator ]] || fail_case "$1: an emulator ran"
}
# stops NAME MESSAGE HOOK COMPILER: with a whole library, a setup failure before anything is prepared or started.
stops() {
    begin_case
    script "$tools" "$3" "$4" "$work/whole"
    is_setup_failure "$1" "$2"
    expect_left "$1" "$repo/build" absent
    nothing_started "$1"
    end_case "$1" 'setup failure, status 2'
}
# reaches_compiler NAME PATH-VALUE HOOK: the checks pass, and the compiler's own failure is not called a setup failure.
reaches_compiler() {
    begin_case
    script "$2" "$3" "$work/compiler" "$work/whole"
    [[ -e $ran ]] || fail_case "$1: the compiler did not run: $said"
    [[ $status == 7 ]] || fail_case "$1: test status $status, expected the compiler's 7"
    [[ $printed == "$READY" ]] || fail_case "$1: standard output is [$printed]"
    [[ -z $said ]] || fail_case "$1: standard error is [$said]"
    [[ ! -e $ran_emulator ]] || fail_case "$1: an emulator ran"
    end_case "$1" 'compiler status 7, test status 7'
}

no_compiler='no executable compiler file at'
no_runner='ABLA_AARCH64_RUN is not an executable file:'
stops 'a missing compiler' "$no_compiler $work/missing" "$work/runner" "$work/missing"
stops 'a compiler that is not executable' "$no_compiler $work/plain-file" "$work/runner" "$work/plain-file"
stops 'a directory as the compiler' "$no_compiler $work/qemu-bin" "$work/runner" "$work/qemu-bin"
stops 'no emulator' 'no AArch64 emulator: qemu-aarch64 not found and ABLA_AARCH64_RUN is empty or not set' \
    '' "$work/compiler"
stops 'no emulator, no runner variable' 'no AArch64 emulator: qemu-aarch64 not found and ABLA_AARCH64_RUN is empty or not set' \
    unset "$work/compiler"
stops 'a runner path that is not there' "$no_runner $work/missing" "$work/missing" "$work/compiler"
stops 'a runner path that is not executable' "$no_runner $work/plain-file" "$work/plain-file" "$work/compiler"
stops 'a directory as the runner' "$no_runner $work/qemu-bin" "$work/qemu-bin" "$work/compiler"
reaches_compiler 'a runner path, with no qemu-aarch64' "$tools" "$work/runner"
reaches_compiler 'a runner name, not checked' "$tools" no-such-runner
reaches_compiler 'qemu-aarch64 on PATH' "$work/qemu-bin:$tools" ''
reaches_compiler 'qemu-aarch64 on PATH, no runner variable' "$work/qemu-bin:$tools" unset

# A library failure through the test itself: its status and line come out, nothing is started, and only the project
# file was written.
begin_case
script "$tools" "$work/runner" "$work/compiler" "$work/no-core"
is_setup_failure 'a library failure through the test' "no $work/no-core/stdlib/abla/crypto/bignum/core.ab"
expect_left 'a library failure through the test' "$output" "$early"
nothing_started 'a library failure through the test'
end_case 'a library failure through the test' 'setup failure, status 2'

[[ $failures == 0 ]] || { echo "android pointer-tags setup: $failures failed check(s) in $cases cases" >&2; exit 1; }
echo "android pointer-tags setup: all $cases cases passed"

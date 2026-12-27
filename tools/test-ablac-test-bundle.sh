#!/usr/bin/env bash
# `ablac test` over many files builds them as bundles (test_runner.ab) and reports
# exactly what building and running each file on its own (--each) reports: files with
# the same top-level names (`main`, helpers) share a bundle under their aliases, two
# that declare the same extension member go to separate bundles, a file whose import
# has an error is dropped from its bundle and built on its own (which reports the
# error), a crash fails only its own test, and a test's exit status is reported as is.
# Shared modules count too: two that declare the same public name (`ApiResult`), each
# imported by other tests, put those tests in separate bundles with no file built on
# its own, while overloads (`render(int)` and `render(string)`, two `Box.label`s) and
# private names share one. Two runs at once in one directory, over other files, each
# report their own results (each bundle's build is named by its files).
set -euo pipefail

compiler=${1:-build/ablac.bin}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
case $compiler in /*) ;; *) compiler=$project_root/$compiler ;; esac
cd "$project_root"
cases=tests/cases/test-bundle
work=build/test-bundle-check
rm -rf "$work"
mkdir -p "$work"
fail() {
    echo "test bundle: $1" >&2
    exit 1
}
# The last line before the test starts identifies the running file, even
# if it never returns. Exercise the bundle and the standalone runner.
mkdir "$work/progress"
for name in first second; do
    printf 'import "abla/io"\nfun main: int {\n    println("body %s")\n    0\n}\n' "$name" >"$work/progress/$name.test.ab"
done
for mode in bundled each; do
    options=()
    if [[ $mode == each ]]; then options+=(--each); fi
    "$compiler" test -v "${options[@]}" "$work/progress" >"$work/progress.out"
    if [[ $mode == bundled ]]; then
        grep -q "^2 files, 1 bundle (" "$work/progress.out" || fail "expected a single bundle"
        grep "^bundle 0 (2 files" "$work/progress.out" >/dev/null
    fi
    for name in first second; do
        grep -B1 -Fx "body $name" "$work/progress.out" | grep -Fx "RUN $work/progress/$name.test.ab" >/dev/null ||
            fail "no progress line before $name ($mode)"
    done
done
"$compiler" test "$work/progress" >"$work/quiet.out"
if grep '^RUN ' "$work/quiet.out"; then fail 'unexpected progress without -v'; fi

status=0
"$compiler" test -v "$cases" > "$work/bundled.out" 2> "$work/bundled.err" || status=$?
[[ $status -eq 1 ]] || { cat "$work/bundled.out" "$work/bundled.err" >&2; fail "a suite with failures exited $status"; }
status=0
"$compiler" test --each "$cases" > "$work/each.out" 2> "$work/each.err" || status=$?
[[ $status -eq 1 ]] || fail "--each exited $status"
grep -E '^(PASS|FAIL) ' "$work/bundled.out" | sort > "$work/bundled.results"
grep -E '^(PASS|FAIL) ' "$work/each.out" | sort > "$work/each.results"
diff "$work/each.results" "$work/bundled.results" > "$work/results.diff" ||
    { cat "$work/results.diff" >&2; fail "bundled results differ from --each's"; }
expect() { grep -qx "$1" "$work/bundled.results" || { cat "$work/bundled.out" >&2; fail "expected: $1"; }; }
for name in pass-number pass-text state extension-one extension-two; do
    expect "PASS $cases/$name.test.ab"
done
expect "FAIL $cases/exit.test.ab (exit 3)"
expect "FAIL $cases/broken.test.ab (build)"
grep -q "^FAIL $cases/crash.test.ab (exit [1-9][0-9]*)$" "$work/bundled.results" || fail "the crash was not reported"
grep -qx "5 passed, 3 failed" "$work/bundled.out" || fail "the summary"
# Two bundles (the extension clash): the second has one file, built on its own; the
# broken file is dropped from the first and built alone, which reports its error.
grep -q "^bundle 0 (6 files" "$work/bundled.out" || { cat "$work/bundled.out" >&2; fail "bundle 0"; }
grep -qx "bundle 1: one file, built on its own: $cases/extension-two.test.ab" "$work/bundled.out" ||
    fail "bundle 1"
grep -qx "  $cases/broken.test.ab" "$work/bundled.out" || fail "the broken file was not dropped"
grep -q "missing.ab" "$work/bundled.err" || fail "the broken file's own build did not report its error"

shared=tests/cases/test-bundle-shared
status=0
"$compiler" test -v "$shared" > "$work/shared.out" 2> "$work/shared.err" || status=$?
[[ $status -eq 0 ]] || { cat "$work/shared.out" "$work/shared.err" >&2; fail "the shared-module suite exited $status"; }
status=0
"$compiler" test --each "$shared" > "$work/shared-each.out" 2>&1 || status=$?
[[ $status -eq 0 ]] || fail "the shared-module suite's --each exited $status"
grep -E '^(PASS|FAIL) ' "$work/shared.out" | sort > "$work/shared.results"
grep -E '^(PASS|FAIL) ' "$work/shared-each.out" | sort > "$work/shared-each.results"
diff "$work/shared-each.results" "$work/shared.results" > "$work/shared.diff" ||
    { cat "$work/shared.diff" >&2; fail "shared-module bundled results differ from --each's"; }
grep -qx "8 passed, 0 failed" "$work/shared.out" || { cat "$work/shared.out" >&2; fail "the shared-module summary"; }
grep -q "^8 files, 2 bundles (" "$work/shared.out" || { cat "$work/shared.out" >&2; fail "the shared-module partition"; }
! grep -q "on their own" "$work/shared.out" || { cat "$work/shared.out" >&2; fail "a shared-module file was built on its own"; }
# The bundle a file landed in: the last "bundle <n> (" line above its own line.
bundle_of() {
    awk -v file="  $shared/$1" '/^bundle [0-9]+ \(/ { bundle = $2 } $0 == file { print bundle }' "$work/shared.out"
}
for name in label-number label-text number number-again render-number render-text; do
    [[ $(bundle_of "$name.test.ab") == 0 ]] || { cat "$work/shared.out" >&2; fail "$name.test.ab is not in bundle 0"; }
done
for name in text text-again; do
    [[ $(bundle_of "$name.test.ab") == 1 ]] || { cat "$work/shared.out" >&2; fail "$name.test.ab is not in bundle 1"; }
done
# Runs over other files never write the same build (-v names each bundle's), so two at
# once in one directory can't run each other's programs.
paths() { sed -nE 's/^bundle [0-9]+ \([0-9]+ files, (.*)\):$/\1/p' "$1" | sort; }
[[ -n $(paths "$work/bundled.out") && -n $(paths "$work/shared.out") ]] || fail "-v named no bundle builds"
[[ -z $(comm -12 <(paths "$work/bundled.out") <(paths "$work/shared.out")) ]] ||
    fail "runs over other files share a bundle build: $(comm -12 <(paths "$work/bundled.out") <(paths "$work/shared.out") | tr '\n' ' ')"
# Two runs at once in one directory, over other files: each reports what it did alone.
s1=0; s2=0
"$compiler" test "$cases" > "$work/both-cases.out" 2>/dev/null & first=$!
"$compiler" test "$shared" > "$work/both-shared.out" 2>/dev/null & second=$!
wait $first || s1=$?
wait $second || s2=$?
[[ $s1 -eq 1 && $s2 -eq 0 ]] || fail "concurrent runs exited $s1 and $s2"
grep -E '^(PASS|FAIL) ' "$work/both-cases.out" | sort | diff "$work/bundled.results" - > "$work/both.diff" ||
    { cat "$work/both.diff" >&2; fail "a concurrent run's results differ"; }
grep -E '^(PASS|FAIL) ' "$work/both-shared.out" | sort | diff "$work/shared.results" - > "$work/both.diff" ||
    { cat "$work/both.diff" >&2; fail "the other concurrent run's results differ"; }
echo "test bundle: bundled results match --each (duplicate names, extension clash, broken import, crash, exit status, shared-module clash, concurrent runs)"

# Discovery may be shared with the first build, but a test can change input
# for a later bundle. Preserve size and mtime to catch accidentally retaining
# the old discovery state across those executions.
mutation="$work/mutation"
mkdir -p "$mutation"
cat > "$mutation/change.sh" <<'SH'
# Rewrite a file to different content of the same size and the same mtime (ns).
p=$1
size=$(wc -c < "$p")
before=$(stat -c %y "$p")
touch -r "$p" "$p.stamp"
printf 'fun secondValue(): int = 2\n' > "$p"
touch -r "$p.stamp" "$p"
rm -f "$p.stamp"
[ "$(wc -c < "$p")" = "$size" ] && [ "$(stat -c %y "$p")" = "$before" ]
SH
cat > "$mutation/first.ab" <<EOF
import "abla/sys/linux/process"
fun string.discoveryClash(): int = 1
fun firstMutation(): int {
    val command = linuxCommand("bash")
    command.argument("$mutation/change.sh")
    command.argument("$mutation/value.ab")
    command.run()
}
EOF
cat > "$mutation/second.ab" <<'AB'
fun string.discoveryClash(): int = 2
AB
for name in first first-again; do
    cat > "$mutation/$name.test.ab" <<'AB'
import "first.ab"
fun main: int = firstMutation()
AB
done
for name in second second-again; do
    cat > "$mutation/$name.test.ab" <<'AB'
import "second.ab"
import "value.ab"
fun main: int = if (secondValue() == 2) 0 else 1
AB
done
for round in cold warm; do
    printf '%s\n' 'fun secondValue(): int = 1' > "$mutation/value.ab"
    "$compiler" test -v "$mutation/first.test.ab" "$mutation/first-again.test.ab" \
        "$mutation/second.test.ab" "$mutation/second-again.test.ab" \
        > "$work/mutation-$round.out" 2> "$work/mutation-$round.err" ||
        { cat "$work/mutation-$round.out" "$work/mutation-$round.err" >&2; fail "discovery persisted across a test's input edit ($round)"; }
    grep -q '^4 files, 2 bundles (' "$work/mutation-$round.out" || fail "the discovery-mutation partition"
    grep -qx '4 passed, 0 failed' "$work/mutation-$round.out" || fail "the discovery-mutation results"
done
echo 'test bundle: discovery is scoped before test execution, including same-size edits with restored mtime'

# An unchanged generated bundle is a stable source input. Compare content,
# not timestamps, and regenerate a file whose bytes were replaced.
stable="$work/stable"
mkdir -p "$stable"
for name in one two; do
    printf '%s\n' 'fun main: int = 0' > "$stable/$name.test.ab"
done
"$compiler" test -v "$stable" > "$work/stable-first.out" 2> "$work/stable-first.err" || fail 'initial stable bundle'
stable_output=$(paths "$work/stable-first.out")
[[ -n $stable_output && $(printf '%s\n' "$stable_output" | wc -l) -eq 1 ]] || fail 'one stable bundle'
stable_root="$stable_output.ab"
stable_state() { stat -c '%d %i %y' "$stable_root"; sha256sum "$stable_root" | cut -d' ' -f1; }
stable_state > "$work/stable-state.txt"
"$compiler" test -v "$stable" > "$work/stable-again.out" 2> "$work/stable-again.err" || fail 'unchanged stable bundle'
[[ $(stable_state) == $(cat "$work/stable-state.txt") ]] || fail 'unchanged generated bundle was rewritten'
printf 'invalid generated input\n' > "$stable_root"
"$compiler" test -v "$stable" > "$work/stable-repair.out" 2> "$work/stable-repair.err" || fail 'repaired stable bundle'
[[ $(sha256sum "$stable_root" | cut -d' ' -f1) == $(tail -n 1 "$work/stable-state.txt") ]] || fail 'generated bundle was not repaired'
for run in first again repair; do
    grep -qx '2 passed, 0 failed' "$work/stable-$run.out" || fail "stable bundle results ($run)"
done
echo 'test bundle: unchanged generated input keeps its inode and mtime, changed content is regenerated'

# Two failing assertion programs must report their own call sites in both modes.
locations=tests/cases/test-assertion-locations
checks="$work/locations.expected"
cat > "$checks" <<'LINES'
first.test.ab:7: assertion failed
first.test.ab:8: named
first.test.ab:9: rows: expected 42, got 41
first.test.ab:10: expected "after", got "before"
first.test.ab:11: expected false, got true
first.test.ab:12: float: expected 1, got 0.5
helpers.ab:5: aliased in helper
second.test.ab:4: module two
LINES

for mode in bundled each; do
    flag=
    if [[ $mode == each ]]; then flag=--each; fi
    status=0
    "$compiler" test "$locations" --no-cache $flag >"$work/locations-$mode.out" 2>&1 || status=$?
    [[ $status -eq 1 ]] || { cat "$work/locations-$mode.out" >&2; fail "assertion test exited $status"; }
    while IFS= read -r line; do
        grep -Fq "$locations/$line" "$work/locations-$mode.out" ||
            { cat "$work/locations-$mode.out" >&2; fail "missing assertion location $line"; }
    done < "$checks"
    grep -qx '8 checks, 7 failed' "$work/locations-$mode.out" || fail "first assertion summary"
    grep -qx '1 check, 1 failed' "$work/locations-$mode.out" || fail "second assertion summary"
    grep -qx '0 passed, 2 failed' "$work/locations-$mode.out" || fail "assertion suite summary"
done
echo 'test bundle: assertions identify caller files and lines in bundled and separate builds'

for mode in interp jit auto; do
    ABLA_COMPILE_EVAL="$mode" "$compiler" build "$locations/staged.ab" --fast --no-cache \
        -o "$work/staged-$mode" >"$work/staged-$mode.log" 2>&1 ||
        { cat "$work/staged-$mode.log" >&2; fail "staged assertion failed to build under $mode"; }
    "$work/staged-$mode" || fail "staged assertion produced a different value under $mode"
    grep -Fq "$locations/staged.ab:3: staged failure" "$work/staged-$mode.log" ||
        { cat "$work/staged-$mode.log" >&2; fail "staged assertion did not report its location under $mode"; }
done
echo 'test bundle: staged assertions identify their call sites under interp, jit and auto'

# A failed library check must survive a missing or ignored testsPassed(), even
# inside a bundle. Unrelated output and user globals are not test results.
checks="$work/checks"
mkdir -p "$checks"
cat > "$checks/zero.ab" <<'AB'
import "abla/test"
fun main: int {
    expect(false, "first")
    expectEqual(2, 1, "second")
    0
}
AB
cat > "$checks/implicit.ab" <<'AB'
import "abla/test"
fun main {
    expect(false, "implicit")
}
AB
cat > "$checks/code.ab" <<'AB'
import "abla/test"
fun main: int {
    expect(false, "custom")
    7
}
AB
cat > "$checks/plain.ab" <<'AB'
import "abla/io"
var __ablaTestFailures = 1
fun main: int {
    println("FAIL is just text $__ablaTestFailures")
    0
}
AB
# Ordinary builds and test executables must not reuse each other's cache entry.
"$compiler" build --fast "$checks/zero.ab" -o "$checks/ordinary"
"$checks/ordinary" > /dev/null
for mode in single bundled each; do
    case $mode in
        single) set -- --fast "$checks/implicit.ab" ;;
        bundled) set -- -v "$checks/zero.ab" "$checks/code.ab" ;;
        each) set -- --fast --each "$checks/zero.ab" "$checks/code.ab" "$checks/plain.ab" ;;
    esac
    status=0
    "$compiler" test "$@" > "$checks/$mode" 2>&1 || status=$?
    [[ $status == 1 ]] || { cat "$checks/$mode" >&2; fail "failed checks ($mode) exited $status"; }
    case $mode in
        single)
            grep -Fx "FAIL $checks/implicit.ab (exit 1)" "$checks/$mode"
            grep -Fx "0 passed, 1 failed" "$checks/$mode" ;;
        bundled|each)
            grep -Fx "FAIL $checks/zero.ab (exit 1)" "$checks/$mode"
            grep -Fx "FAIL $checks/code.ab (exit 7)" "$checks/$mode"
            grep -F ': first' "$checks/$mode"
            grep -F ': second' "$checks/$mode"
            if [[ $mode == bundled ]]; then
                grep -F 'bundle 0 (2 files,' "$checks/$mode"
                grep -Fx "0 passed, 2 failed" "$checks/$mode"
            else
                grep -Fx "PASS $checks/plain.ab" "$checks/$mode"
                grep -Fx "1 passed, 2 failed" "$checks/$mode"
            fi ;;
    esac
done
"$compiler" build --fast "$checks/zero.ab" -o "$checks/again"
"$checks/again" > /dev/null

# Copying a failed assertion's location, a stem, or a label filter
# must point to a runnable file selection without running any tests.
selection_error() {
    local rc=0
    "$compiler" test "$@" >"$work/out" 2>"$work/err" || rc=$?
    [[ $rc == 2 && ! -s $work/out ]] || fail "unexpected selection result: $*"
}
for option in --filter --filter=adult; do
    selection_error "$work/progress" "$option" adult
    grep -F 'Select whole files instead of check labels' "$work/err"
done
selection_error "$work/progress/first"
grep -F "Did you mean '$work/progress/first.test.ab'?" "$work/err"
cp "$work/progress/first.test.ab" "$work/a test.ab"
selection_error "$work/a test.ab:6"
grep -F "ablac test '$work/a test.ab'" "$work/err"
selection_error "$work/no.ab:6"
if grep -F 'Run the whole file' "$work/err"; then fail 'suggested a nonexistent file'; fi
grep -F 'retrying the following files separately' "$work/bundled.out"

# A fresh process for every run. Fail on the second and never start the third
# or the next file, both for a shared executable and for --each.
mkdir "$work/repeat"
cat >"$work/repeat/a.test.ab" <<AB
import "abla/fs"
fun main: int {
    val marker = Path("$work/marker")
    if (marker.exists()) return 7
    if (marker.writeTextAtomic("first")) 0 else 8
}
AB
printf 'fun main: int = 0\n' >"$work/repeat/b.test.ab"
for mode in '' --each; do
    rm -f "$work/marker"
    status=0
    "$compiler" test $mode --repeat 3 "$work/repeat/a.test.ab" "$work/repeat/b.test.ab" >"$work/repeated" || status=$?
    [[ $status == 1 ]]
    grep -Fx "$work/repeat/a.test.ab: run 2 of 3 failed (1 passed)" "$work/repeated"
    [[ $(grep -c '^FAIL ' "$work/repeated") == 1 ]]
    ! grep -F 'PASS ' "$work/repeated" | grep -q 'b.test.ab' || fail 'continued after failure'
done
"$compiler" test "$work/repeat/b.test.ab" --repeat 3 >"$work/repeated"
[[ $(grep -c '^PASS ' "$work/repeated") == 3 ]]
grep -Fx "$work/repeat/b.test.ab: 3 of 3 runs passed" "$work/repeated"
for n in 0 -1 word 9223372036854775808 ''; do
    status=0
    "$compiler" test "$work/repeat/b.test.ab" --repeat $n >"$work/repeated" 2>&1 || status=$?
    [[ $status == 2 ]]
    grep -Fq -- '--repeat needs a positive whole number' "$work/repeated"
done

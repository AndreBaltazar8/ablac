#!/usr/bin/env bash
# `ablac fix`: the editor's quick fixes applied to files (tests/cases/fix/existing.ab: an unused import, a conversion that converts
# nothing, a trailing `return` of a void body, `x = x + y`). With no path it prints its usage and changes nothing; a dry run prints
# the diff and leaves the file as it was; --write gives existing.expected.ab, and a second run has nothing to do; --check exits 2
# for incomplete analysis, otherwise 1 for applicable fixes or 0 for none. --only takes the codes named. Both programs
# build and exit 42. The checks are tested with planted fixes: ABLA_FIX_CONTROL=parse (a new text that does not parse to
# the same program), =type (a conversion replaced by a string) and =retype (a fix that changes a type with no error,
# tests/cases/fix/retype.ab), each fix left with its reason and the file unchanged.
# W_SIZE_COMPARISON is checked on tests/cases/fix/size.ab against size.expected.ab,
# W_LOGICAL_ASSIGNMENT on logical.ab against logical.expected.ab,
# W_BYTE_NUMBER on bytes.ab against bytes.expected.ab, and the default fixes of W_COPY_CALL, W_POSITIONAL_CONSTRUCTOR and W_INDEX_LOOP on copy.ab,
# positional.ab and index.ab; several files and a directory (multi/), a program with compile-time code (compile-time.ab), and code a
# subparser runs (subparser/).
set -euo pipefail
compiler=${1:-build/ablac.bin}
# The checks run in build/fix, so a relative compiler path is taken from where the script was started.
[[ $compiler == /* ]] || compiler=$PWD/$compiler
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cases="$project_root/tests/cases/fix"
work="$project_root/build/fix"
fail() { echo "fix: $1"; [[ -f ${2:-} ]] && cat "$2"; exit 1; }
check_status() {
    local expected=$1 log=$2 actual=0
    shift 2
    "$compiler" fix "$@" --check > "$log" 2>&1 || actual=$?
    [[ $actual -eq $expected ]] || fail "fix $* --check exited $actual, expected $expected" "$log"
}
rm -rf "$work"; mkdir -p "$work"
cd "$work"
# Exercise the first guard directly, before the independent semantic check can mask a missed change.
"$compiler" build "$cases/parameter-guard.ab" --fast -o parameter-guard >parameter-guard.log 2>&1 ||
    fail "could not build the parameter guard test" parameter-guard.log
./parameter-guard >>parameter-guard.log 2>&1 || fail "parameter change outside an edit" parameter-guard.log
# A spelling repair stays advisory. The suggested command must work from
# the current directory and name the entry that produced the error.
cat >"two words.ab" <<'AB'
fun greeting(): string = "hello"
fun main: string = greetin()
AB
check_status 2 spelling.log "two words.ab"
grep -Fx 'help: Did you mean `greeting`?' spelling.log || fail "lost spelling hint" spelling.log
grep -Fx "help: run \`ablac build 'two words.ab'\` for full diagnostics" spelling.log ||
    fail "missing runnable build hint" spelling.log
"$compiler" fix "two words.ab" >preview.log
grep -Fx 'help: Did you mean `greeting`?' preview.log
grep -Fx 'fun main: string = greetin()' "two words.ab"
rm "two words.ab"
cp "$cases/existing.ab" main.ab

set +e
"$compiler" fix > none.log 2>&1
status=$?
set -e
[[ $status -eq 2 ]] && grep -q '^usage: ablac fix' none.log || fail "no path: not the usage ($status)" none.log
cmp -s main.ab "$cases/existing.ab" || fail "no path changed a file"

"$compiler" fix main.ab > dry.log 2>&1 || fail "the dry run failed" dry.log
cmp -s main.ab "$cases/existing.ab" || fail "the dry run changed the file"
grep -qxF -- '-    total = total + 1' dry.log && grep -qxF -- '+    total += 1' dry.log && grep -qxF -- '-    return' dry.log ||
    fail "the dry run's diff" dry.log
grep -qF 'would apply 5 fix(es) in 1 file(s) (W_COMPOUND_ASSIGNMENT 1, W_REDUNDANT_CONVERSION 1, W_REDUNDANT_RETURN 1, W_UNUSED_IMPORT 2); 0 left' dry.log ||
    fail "the dry run's count" dry.log

check_status 1 check.log main.ab
cmp -s main.ab "$cases/existing.ab" || fail "--check changed the file"

"$compiler" fix main.ab --write > write.log 2>&1 || fail "--write failed" write.log
cmp -s main.ab "$cases/existing.expected.ab" || { diff main.ab "$cases/existing.expected.ab" || true; fail "--write did not give existing.expected.ab"; }
"$compiler" fix main.ab --write > again.log 2>&1 || fail "the second run failed" again.log
grep -qF 'applied 0 fix(es) in 0 file(s); 0 left' again.log || fail "the second run found more" again.log
check_status 0 check2.log main.ab

cp "$cases/existing.ab" only.ab
"$compiler" fix only.ab --only W_REDUNDANT_RETURN --write > only.log 2>&1 || fail "--only failed" only.log
grep -qF 'applied 1 fix(es) in 1 file(s) (W_REDUNDANT_RETURN 1)' only.log && grep -q 'int(n)' only.ab && ! grep -qx '    return' only.ab ||
    fail "--only W_REDUNDANT_RETURN changed more or less" only.log

for control in parse type; do
    cp "$cases/existing.ab" "$control.ab"
    ABLA_FIX_CONTROL=$control "$compiler" fix "$control.ab" --write > "$control.log" 2>&1 || fail "control $control failed" "$control.log"
    want=$([[ $control == parse ]] && echo 'the edited text does not parse to the same program' || echo 'prospective edit introduces compiler diagnostics')
    grep -q "^skipped W_REDUNDANT_CONVERSION .*$want" "$control.log" || fail "control $control: the planted fix was not left" "$control.log"
    grep -q 'int(n)' "$control.ab" || fail "control $control: the planted fix was written" "$control.log"
done

# A fix that parses to the same program and adds no error, but changes a type (retype.ab: `f32(1.5)` written as `1.5`), is left.
cp "$cases/retype.ab" retype.ab
ABLA_FIX_CONTROL=retype "$compiler" fix retype.ab --write > retype.log 2>&1 || fail "control retype failed" retype.log
grep -q '^skipped W_COMPOUND_ASSIGNMENT .*the type of `half` on line 7 changes from f32 to f64' retype.log ||
    fail "control retype: the planted fix was not left for its type" retype.log
grep -q 'val half = f32(1.5)' retype.ab || fail "control retype: the planted fix was written" retype.log

# W_SIZE_COMPARISON: a size compared with zero, of an array, a string or a map by name or field chain (size.ab), and nothing else.
cp "$cases/size.ab" size.ab
"$compiler" fix size.ab --only W_SIZE_COMPARISON --write > size.log 2>&1 || fail "W_SIZE_COMPARISON failed" size.log
cmp -s size.ab "$cases/size.expected.ab" || { diff size.ab "$cases/size.expected.ab" || true; fail "W_SIZE_COMPARISON did not give size.expected.ab" size.log; }

# W_LOGICAL_ASSIGNMENT: `ok = ok && x` is `ok &&= x`, and `||` the same (logical.ab); another name on the left is left alone.
cp "$cases/logical.ab" logical.ab
"$compiler" fix logical.ab --only W_LOGICAL_ASSIGNMENT --write > logical.log 2>&1 || fail "W_LOGICAL_ASSIGNMENT failed" logical.log
grep -qF "W_LOGICAL_ASSIGNMENT 3" logical.log || fail "W_LOGICAL_ASSIGNMENT: not three fixes" logical.log
cmp -s logical.ab "$cases/logical.expected.ab" || { diff logical.ab "$cases/logical.expected.ab" || true; fail "W_LOGICAL_ASSIGNMENT did not give logical.expected.ab" logical.log; }

# W_BYTE_NUMBER: a byte of a string or an array<u8> compared with a printable number has it written as its character (bytes.ab).
cp "$cases/bytes.ab" bytes.ab
"$compiler" fix bytes.ab --only W_BYTE_NUMBER --write > bytes.log 2>&1 || fail "W_BYTE_NUMBER failed" bytes.log
cmp -s bytes.ab "$cases/bytes.expected.ab" || { diff bytes.ab "$cases/bytes.expected.ab" || true; fail "W_BYTE_NUMBER did not give bytes.expected.ab" bytes.log; }

# W_COPY_CALL, W_POSITIONAL_CONSTRUCTOR, W_WHEN_LADDER and W_INDEX_LOOP (their own hints), taken by default: copy.ab, positional.ab,
# ladder.ab and index.ab.
for hint in copy:W_COPY_CALL positional:W_POSITIONAL_CONSTRUCTOR ladder:W_WHEN_LADDER \
    ladder-comment:W_WHEN_LADDER ladder-or:W_WHEN_LADDER index:W_INDEX_LOOP; do
    name=${hint%%:*}
    cp "$cases/$name.ab" "$name.ab"
    "$compiler" fix "$name.ab" --write > "$name.log" 2>&1 || fail "${hint#*:} failed" "$name.log"
    grep -qF "${hint#*:} 1" "$name.log" || fail "${hint#*:} was not applied by default" "$name.log"
    cmp -s "$name.ab" "$cases/$name.expected.ab" || { diff "$name.ab" "$cases/$name.expected.ab" || true; fail "${hint#*:} did not give $name.expected.ab" "$name.log"; }
done
cp "$cases/ladder-unhandled.ab" ladder-unhandled.ab
"$compiler" fix ladder-unhandled.ab --only W_WHEN_LADDER --write > ladder-unhandled.log 2>&1 ||
    fail "W_WHEN_LADDER: negative cases failed to analyze" ladder-unhandled.log
grep -qF 'applied 0 fix(es)' ladder-unhandled.log &&
    cmp -s ladder-unhandled.ab "$cases/ladder-unhandled.ab" ||
    fail "W_WHEN_LADDER rewrote a mixed, duplicate, or inline-comment ladder" ladder-unhandled.log

cp "$cases/annotation.ab" annotation-default.ab
"$compiler" fix annotation-default.ab > annotation-default.log 2>&1 ||
    fail "W_REDUNDANT_ANNOTATION default run failed" annotation-default.log
! grep -qF 'W_REDUNDANT_ANNOTATION' annotation-default.log ||
    fail "W_REDUNDANT_ANNOTATION appeared in the default fixes" annotation-default.log
cp "$cases/annotation.ab" annotation.ab
"$compiler" fix annotation.ab --only W_REDUNDANT_ANNOTATION --write > annotation.log 2>&1 ||
    fail "W_REDUNDANT_ANNOTATION failed" annotation.log
grep -qF 'W_REDUNDANT_ANNOTATION 2' annotation.log &&
    cmp -s annotation.ab "$cases/annotation.expected.ab" ||
    fail "W_REDUNDANT_ANNOTATION did not keep the contextual or already-used annotations" annotation.log

# Several files, and a directory (multi/): one analysis an entry, the first named file no earlier analysis reached. Named, main.ab and
# other.ab are fixed and lib.ab, which main.ab imports but is not named, is left as it is; the directory has all three fixed.
rm -rf named folder
cp -r "$cases/multi" named
cp -r "$cases/multi" folder
"$compiler" fix named/main.ab named/other.ab --write > named.log 2>&1 || fail "two files failed" named.log
grep -qF "applied 2 fix(es) in 2 file(s)" named.log || fail "two files: not two fixes in two files" named.log
cmp -s named/lib.ab "$cases/multi/lib.ab" || fail "two files: lib.ab, not named, was changed" named.log
"$compiler" fix folder --write > folder.log 2>&1 || fail "a directory failed" folder.log
grep -qF "applied 3 fix(es) in 3 file(s)" folder.log || fail "a directory: not three fixes in three files" folder.log
for file in main lib other; do
    cmp -s "folder/$file.ab" "$cases/multi.expected/$file.ab" || fail "a directory: $file.ab is not multi.expected/$file.ab" folder.log
    [[ $file == lib ]] || cmp -s "named/$file.ab" "$cases/multi.expected/$file.ab" || fail "two files: $file.ab is not multi.expected/$file.ab" named.log
done

# Only the project entry loads the type of the constructor. Fix that library
# alone, using the entry for context and preserving every other file.
cp -r "$cases/project-entry" "project entry"
"$compiler" fix "project entry/src/lib.ab" --only W_POSITIONAL_CONSTRUCTOR --write > entry.log 2>&1 ||
    fail "project entry: fix failed" entry.log
grep -qF 'W_POSITIONAL_CONSTRUCTOR 1' entry.log &&
    grep -qF 'Wide(a = 42, b = 2,' "project entry/src/lib.ab" ||
    fail "project entry: library was not fixed through the entry graph" entry.log
for file in main types; do
    cmp -s "project entry/src/$file.ab" "$cases/project-entry/src/$file.ab" ||
        fail "project entry: an unrequested file was changed"
done

# The default project entry is src/main.ab. It gives the same result.
cp -r "$cases/project-entry" default-entry
sed -i '/^entry =/d' default-entry/abla.toml
"$compiler" fix default-entry/src/lib.ab --only W_POSITIONAL_CONSTRUCTOR > default-entry.log 2>&1 ||
    fail "default project entry: fix failed" default-entry.log
grep -qF 'W_POSITIONAL_CONSTRUCTOR 1' default-entry.log ||
    fail "default project entry: no hint" default-entry.log

# Strict imports make Wide unimported through the entry, and unknown when
# retrying the named file alone. Report the latter to prove it was retried.
cp -r "$cases/project-entry" incomplete
sed -i 's/"flat"/"imports"/' incomplete/abla.toml
"$compiler" fix incomplete/src/lib.ab --only W_POSITIONAL_CONSTRUCTOR > incomplete.log 2>&1 ||
    fail "incomplete analysis: fix failed" incomplete.log
grep -q '^no hints: analysis incomplete (E_SEMANTIC: call.target:Wide.*) in incomplete/src/lib.ab:[0-9][0-9]*:[0-9][0-9]*$' incomplete.log ||
    fail "incomplete analysis: no error from the file's own analysis" incomplete.log
! grep -q '^fix: would apply 0' incomplete.log ||
    fail "incomplete analysis: printed a zero-fix summary" incomplete.log

# A dependency's parse error can prevent all typing while the named files
# have no diagnostics of their own. Retrying an independent file works.
mkdir -p partial/src
printf 'name = "hint-partial"\n' > partial/abla.toml
printf 'import "./independent.ab"\nimport "./blocked.ab"\nfun main: int = answer()\n' > partial/src/main.ab
printf 'fun answer(): int {\n    var result = 41\n    result = result + 1\n    result\n}\n' > partial/src/independent.ab
printf 'import "./broken.ab"\nfun blocked(): int = 0\n' > partial/src/blocked.ab
printf 'fun broken(: int = 0\n' > partial/src/broken.ab
"$compiler" fix partial/src/independent.ab partial/src/blocked.ab --only W_COMPOUND_ASSIGNMENT > partial.log 2>&1 ||
    fail "partial project: fix failed" partial.log
grep -qF 'W_COMPOUND_ASSIGNMENT 1' partial.log &&
    grep -q '^no hints: analysis incomplete (E_PARSE_.*) in partial/src/broken.ab:1:[0-9][0-9]* (checking partial/src/blocked.ab)$' partial.log ||
    fail "partial project: an untyped file was treated as covered" partial.log

# Only the final coverage of the selected files counts. The independent
# file succeeds on retry, even when the project entry could not be typed.
check_status 0 filtered.log partial/src/independent.ab --only W_REDUNDANT_RETURN
check_status 1 retry.log partial/src/independent.ab --only W_COMPOUND_ASSIGNMENT
check_status 2 partial-check.log partial/src/independent.ab partial/src/blocked.ab --only W_COMPOUND_ASSIGNMENT
cmp -s partial.log partial-check.log || fail "--check changed the partial preview" partial-check.log
grep -q '^fix: would apply 1 .*; 1 file(s) not checked$' partial-check.log || fail "missing coverage count" partial-check.log
check_status 2 partial-write.log partial/src/independent.ab partial/src/blocked.ab --write --only W_COMPOUND_ASSIGNMENT
grep -qF 'result += 1' partial/src/independent.ab || fail "--write --check missed a fix" partial-write.log
check_status 2 partial-clean.log partial/src/independent.ab partial/src/blocked.ab --only W_COMPOUND_ASSIGNMENT
grep -q '^no hints: analysis incomplete .* (checking partial/src/blocked.ab)$' partial-clean.log &&
    ! grep -q '^fix: would apply' partial-clean.log || fail "expected only a blocked dependency" partial-clean.log

# A check that cannot run must not pass even when no fixes were found.
check_status 2 parse-check.log partial/src/broken.ab
grep -q '^no hints: analysis incomplete (E_PARSE_' parse-check.log || fail "parse failure" parse-check.log
printf '// a valid comment\nfun main: int = "wrong"\n' > wrong.ab
check_status 2 type-check.log wrong.ab
grep -q '^no hints: analysis incomplete (E_SEMANTIC: .*) in wrong.ab:2:17$' type-check.log &&
    grep -q 'ablac build .*full diagnostics' type-check.log &&
    grep -qxF 'fix: 1 file(s) not checked' type-check.log || fail "typing failure" type-check.log
printf 'fun main: int = 0\n' > right.ab
check_status 0 right.log right.ab
if grep -q 'not checked\|full diagnostics' right.log; then fail "clean file reported as incomplete" right.log; fi
printf 'import "./absent.ab"\nfun main: int = 0\n' > missing.ab
check_status 2 missing-check.log missing.ab
grep -q '^no hints: analysis incomplete (E_IMPORT_NOT_FOUND:' missing-check.log || fail "missing dependency" missing-check.log

# Only the first twenty files get individual messages.
mkdir broken
for i in {1..21}; do cp partial/src/broken.ab "broken/$i.ab"; done
check_status 2 many.log broken
[[ $(grep -c '^no hints: analysis incomplete (' many.log) == 20 && $(grep -c 'full diagnostics' many.log) == 1 ]] &&
    grep -qxF 'fix: 21 file(s) not checked' many.log &&
    grep -qxF 'no hints: analysis incomplete in 1 more file(s)' many.log || fail "truncated coverage report" many.log

# The compound assignment produces a direct hint even without a source
# record. A bad path anywhere must prevent every write in the selection.
(
    mkdir source-paths
    cd source-paths
    bad=$'line\nname.ab'
    parent=$'line\ndir'
    mkdir "$parent"
    printf 'fun main: int {\n    var x = 1\n    x = x + 2\n    x\n}\n' > original
    for file in main.ab "$bad" "$parent/main.ab"; do cp original "$file"; done
    refused_path() {
        local status=0
        "$compiler" "$@" > out 2> error || status=$?
        [[ $status != 0 ]] && grep -qF 'file names containing a newline are not supported' error ||
            fail "$1: expected a newline path error, got status $status" error
    }
    refused_path fix main.ab "$bad" --write
    grep -qF 'line\nname.ab"' error || fail "fix: no escaped path" error
    refused_path fix . --write
    refused_path fix-imports "$bad"
    grep -qF 'line\nname.ab"' error || fail "fix-imports: no escaped path" error
    refused_path --emit-llvm "$bad"
    grep -qF '"line\nname.ab"' error || fail "entry: no escaped path" error
    refused_path build "$parent/main.ab" --fast -o program
    (cd "$parent" && refused_path --emit-llvm main.ab)
    printf 'import """\n./line\nname.ab\n"""\nfun other: int = 0\n' > importer.ab
    refused_path --emit-llvm importer.ab
    grep -qF 'line\nname.ab"' error && grep -qxF '  --> importer.ab:1:8' error &&
        [[ $(grep -c '^error\[' error) == 1 ]] || fail "expected escaped import at opening quote" error
    check_status 2 importer.log importer.ab
    grep -qF 'line\nname.ab"' importer.log && grep -qF 'importer.ab:1:8' importer.log ||
        fail "missing analysis location" importer.log
    grep -q '^no hints: analysis incomplete (E_ANALYSIS_SCOPE: .*newline.*) in importer.ab$' importer.log ||
        fail "newline in an imported path" importer.log
    printf '// missing too\nimport """\n./absent\nname.ab\n"""\nfun main: int = 0\n' > missing.ab
    refused_path --emit-llvm missing.ab
    grep -qF 'absent\nname.ab"' error && grep -qxF '  --> missing.ab:2:8' error &&
        [[ $(grep -c '^error\[' error) == 1 ]] || fail "missing path split the import error" error
    for file in main.ab "$bad" "$parent/main.ab"; do cmp original "$file"; done
    for file in 'literal%0A.ab' $'tab\tname.ab' $'cr\rname.ab'; do
        cp original "$file"
        "$compiler" --emit-llvm "$file" > /dev/null
        "$compiler" fix "$file" --write > out
        grep -qF 'x += 2' "$file" || fail "control path was not fixed" out
    done
)

# Apply the complete preview, including its summary, outside any Git repo.
# Compare to --write so a successful patch in the wrong place fails too.
(
    mkdir previews
    cd previews
    export GIT_CEILING_DIRECTORIES="$PWD"
    gnu_patch=patch
    if ! patch --version 2>/dev/null | grep 'GNU patch' >/dev/null; then gnu_patch=gpatch; fi
    preview_case() {
        local dir=$1 text=$2 file
        shift 2
        mkdir -p "$dir/ref"
        for file in "$@"; do
            mkdir -p "$dir/ref/$(dirname "$file")"
            printf %s "$text" > "$dir/ref/$file"
        done
        cp -R "$dir/ref" "$dir/git"
        cp -R "$dir/ref" "$dir/patch"
        (cd "$dir/ref" && "$compiler" fix "$@" > ../diff && "$compiler" fix "$@" --write > ../log)
        (cd "$dir/git" && git apply --unidiff-zero -p1 - < ../diff) || fail "$dir: git apply" "$dir/diff"
        (cd "$dir/patch" && "$gnu_patch" --batch -s -p1 < ../diff) || fail "$dir: GNU patch" "$dir/diff"
        for file in "$@"; do
            cmp "$dir/ref/$file" "$dir/git/$file" && cmp "$dir/ref/$file" "$dir/patch/$file" ||
                fail "$dir: preview differs from --write" "$dir/diff"
        done
    }
    dirty=$'fun main: int = int(42)\n'
    preview_case plain "$dirty" main.ab
    preview_case nested "$dirty" src/main.ab
    preview_case utf8 "$dirty" 'café/🍋.ab'
    grep -Fxq -- '--- a/main.ab' plain/diff
    grep -Fxq -- '+++ b/café/🍋.ab' utf8/diff
    preview_case spaces "$dirty" 'a b.ab'
    preview_case dirspace "$dirty" 'my app/src/main.ab'
    preview_case both "$dirty" 'café 🍋.ab'
    preview_case tab "$dirty" $'tab\tname.ab'
    preview_case quote "$dirty" '"say hi".ab'
    preview_case backslash "$dirty" 'back\ name.ab'
    preview_case controls "$dirty" $'a\r\001\177.ab'
    preview_case multi "$dirty" a.ab 'src/🍋.ab' src/x.ab
    preview_case multispaces "$dirty" z.ab 'src/a b.ab' 'src/é.ab'

    # An empty range at the beginning is 0,0. With 1,0 GNU patch inserts
    # after the first line and still reports success.
    mkdir -p insert/ref
    printf 'fun alpha(): int = 1\n' > insert/ref/alpha.ab
    printf 'fun middle(): int = 2\n' > insert/ref/middle.ab
    printf 'import "./alpha.ab"\nfun roof(): int = 3\n' > insert/ref/roof.ab
    preview_case insert $'import "./middle.ab"\nimport "./roof.ab"\nfun main: int = alpha() + middle() + roof()\n' main.ab
    grep -Fxq '@@ -0,0 +1,1 @@' insert/diff
    unused=$'import "abla/text"\nfun main: int = 0\n'
    preview_case delete "$unused" main.ab
    grep -Fxq '@@ -1,1 +0,0 @@' delete/diff
    preview_case crlf $'fun main: int = int(42)\r\n' main.ab
    preview_case raw $'val text = """\r\n    a\r\n    b\r\n    """\r\nfun main: int = int(42)\r\n' raw.ab
    preview_case eof "${unused%$'\n'}" main.ab
    preview_case nofinal "${dirty%$'\n'}" main.ab
    [[ $(grep -Fxc '\ No newline at end of file' nofinal/diff) == 2 ]]
    preview_case empties $'\n\n'"$dirty"$'\n' main.ab
    preview_case context $'// a\n// b\n// c\n// d\n'"$dirty"$'// e\n// f\n// g\n// h\n' main.ab
    preview_case removed "$unused"$'\n\n\n' main.ab
    preview_case mixed $'// h\r\nfun main: int = int(42)' main.ab
)

# A BOM belongs before the first sorted import and stays when that line
# is removed. Compare entire files, including CRLF and any leading comment.
(
    mkdir boundaries
    cd boundaries
    check_boundary() {
        printf %s "$bom$header$2$nl" > main.ab
        printf %s "$bom$header$3$nl" > expected
        "$compiler" fix main.ab --only "$1" --write > fix.log 2>&1 || fail "$1: write" fix.log
        cmp main.ab expected || fail "$1: wrong bytes" fix.log
    }
    for bom in '' $'\xef\xbb\xbf'; do
        for nl in $'\n' $'\r\n'; do
            for header in '' "// 🍋$nl"; do
                a='import "./alpha.ab"'$nl
                m='import "./middle.ab"'$nl
                r='import "./roof.ab"'$nl
                body="fun main: int = alpha() + middle() + roof()"
                printf 'fun alpha(): int = 1\n' > alpha.ab
                printf 'fun roof(): int = 3\n' > roof.ab
                printf 'import "./alpha.ab"\nimport "./roof.ab"\nfun middle(): int = 2\n' > middle.ab
                check_boundary E_NAME_NOT_IMPORTED "$m$r$nl$body" "$a$m$r$nl$body"
                check_boundary E_NAME_NOT_IMPORTED "$m$a$nl$body" "$r$m$a$nl$body"
                printf 'fun middle(): int = 2\n' > middle.ab
                printf 'import "./middle.ab"\nfun roof(): int = 3\n' > roof.ab
                check_boundary E_NAME_NOT_IMPORTED "$a$r$nl$body" "$a$m$r$nl$body"
                check_boundary W_UNUSED_IMPORT 'import "abla/text"'"$nl"'fun main: int = 0' 'fun main: int = 0'
                before="fun main: int {$nl    var x = 1$nl    "
                after="$nl    x$nl}"
                check_boundary W_COMPOUND_ASSIGNMENT "${before}x = x + 2$after" "${before}x += 2$after"
            done
        done
    done
)

# Strict import checking stops before typing. The CLI must validate the
# entire import repair together and preserve the existing path order.
mkdir missing-imports
cat > missing-imports/main.ab <<'ABLA'
// Sorted imports.
import "./alpha.ab"
import "./roof.ab"

fun main: int = next() + middle() + alpha() + roof()
ABLA
printf 'fun alpha(): int = 2\n' > missing-imports/alpha.ab
printf 'fun middle(): int = 10\n' > missing-imports/middle.ab
printf 'fun next(): int = 20\n' > missing-imports/next.ab
printf 'import "./middle.ab"\nimport "./next.ab"\nfun roof(): int = middle()\n' > missing-imports/roof.ab
cp missing-imports/main.ab missing-imports.original
cat > missing-imports.expected <<'ABLA'
// Sorted imports.
import "./alpha.ab"
import "./middle.ab"
import "./next.ab"
import "./roof.ab"

fun main: int = next() + middle() + alpha() + roof()
ABLA
"$compiler" fix missing-imports/main.ab --only E_NAME_NOT_IMPORTED > missing-imports.preview 2>&1 ||
    fail "missing import preview failed" missing-imports.preview
grep -qF '+import "./middle.ab"' missing-imports.preview &&
    grep -qF '+import "./next.ab"' missing-imports.preview &&
    cmp -s missing-imports/main.ab missing-imports.original || fail "incorrect missing import preview" missing-imports.preview
check_status 1 missing-imports.check missing-imports/main.ab --only E_NAME_NOT_IMPORTED
ABLA_FIX_CONTROL=parse "$compiler" fix missing-imports/main.ab --only E_NAME_NOT_IMPORTED --write > missing-imports.control 2>&1 ||
    fail "missing import parse control failed" missing-imports.control
grep -q 'the edited text does not parse to the same program' missing-imports.control &&
    cmp -s missing-imports/main.ab missing-imports.original || fail "invalid import edit accepted" missing-imports.control
"$compiler" fix missing-imports/main.ab --write > missing-imports.log 2>&1 || fail "missing import repair failed" missing-imports.log
cmp -s missing-imports/main.ab missing-imports.expected || fail "did not write both imports in order" missing-imports.log
"$compiler" fix missing-imports/main.ab --only E_NAME_NOT_IMPORTED --check > missing-imports.again 2>&1 || fail "import repair is not idempotent" missing-imports.again
printf 'import "./roof.ab"\nimport "./alpha.ab"\n\nfun main: int = next() + middle() + alpha() + roof()\n' > missing-imports/descending.ab
printf 'import "./roof.ab"\nimport "./next.ab"\nimport "./middle.ab"\nimport "./alpha.ab"\n\nfun main: int = next() + middle() + alpha() + roof()\n' > missing-imports/descending.expected
"$compiler" fix missing-imports/descending.ab --only E_NAME_NOT_IMPORTED --write > missing-imports/descending.log 2>&1 ||
    fail "descending import repair failed" missing-imports/descending.log
cmp -s missing-imports/descending.ab missing-imports/descending.expected ||
    fail "did not preserve descending imports" missing-imports/descending.log

# A repair cannot pick between two modules or reveal a new type error.
printf 'val sharedValue = 1\n' > missing-imports/left.ab
printf 'val sharedValue = 2\n' > missing-imports/right.ab
printf 'import "./left.ab"\nimport "./right.ab"\nfun facade(): int = 1\n' > missing-imports/facade.ab
printf 'import "./facade.ab"\nfun main: int = sharedValue + facade()\n' > missing-imports/ambiguous.ab
printf 'import "./roof.ab"\nfun main: int = middle() + notDeclared()\n' > missing-imports/unrelated.ab
if "$compiler" build missing-imports/ambiguous.ab --fast -o missing-imports/program > missing-imports/ambiguous-build.log 2>&1; then
    fail "a use without a unique provider compiled" missing-imports/ambiguous-build.log
fi
grep -qF 'more than one module declares this name' missing-imports/ambiguous-build.log ||
    fail "missing diagnostic for competing import providers" missing-imports/ambiguous-build.log
for file in ambiguous unrelated; do
    cp "missing-imports/$file.ab" "missing-imports/$file.before"
    "$compiler" fix "missing-imports/$file.ab" --only E_NAME_NOT_IMPORTED --write > "missing-imports/$file.log" 2>&1 ||
        fail "missing import refusal failed" "missing-imports/$file.log"
    cmp -s "missing-imports/$file.ab" "missing-imports/$file.before" || fail "unsafe import was applied" "missing-imports/$file.log"
done

# The extension import is only diagnosed after the type from the first
# missing import becomes visible. Neither round writes a partial repair.
mkdir missing-imports/chain
printf 'class Box(val number: int)\n' > missing-imports/chain/box.ab
printf 'import "./box.ab"\nfun Box.double(): int = this.number * 2\n' > missing-imports/chain/double.ab
printf 'import "./box.ab"\nimport "./double.ab"\nfun bridge() = 0\n' > missing-imports/chain/bridge.ab
printf 'import "./bridge.ab"\nfun main: int = Box(21).double() + bridge()\n' > missing-imports/chain/main.ab
printf 'import "./bridge.ab"\nimport "./box.ab"\nimport "./double.ab"\nfun main: int = Box(21).double() + bridge()\n' > missing-imports/chain/main.expected
cp missing-imports/chain/bridge.ab missing-imports/chain/bridge.before
"$compiler" fix missing-imports/chain/main.ab --only E_NAME_NOT_IMPORTED --write > missing-imports/chain/main.log 2>&1 ||
    fail "fixed-point import repair failed" missing-imports/chain/main.log
cmp -s missing-imports/chain/main.ab missing-imports/chain/main.expected ||
    { diff -u missing-imports/chain/main.expected missing-imports/chain/main.ab || true; fail "did not repair both layers" missing-imports/chain/main.log; }
cmp -s missing-imports/chain/bridge.ab missing-imports/chain/bridge.before || fail "the repair edited an unselected dependency"
printf 'import "./bridge.ab"\nfun blocked(): int = Box(0).number + bridge()\n' > missing-imports/chain/blocked.ab
printf 'import "./bridge.ab"\nimport "./blocked.ab"\nfun main: int = Box(21).double() + blocked()\n' > missing-imports/chain/scoped.ab
cp missing-imports/chain/scoped.ab missing-imports/chain/scoped.before
cp missing-imports/chain/blocked.ab missing-imports/chain/blocked.before
"$compiler" fix missing-imports/chain/scoped.ab --only E_NAME_NOT_IMPORTED --write > missing-imports/chain/scoped.log 2>&1 ||
    fail "fixed-point scope refusal failed" missing-imports/chain/scoped.log
grep -qF 'no further unique-provider imports in the selected files' missing-imports/chain/scoped.log &&
    cmp -s missing-imports/chain/scoped.ab missing-imports/chain/scoped.before &&
    cmp -s missing-imports/chain/blocked.ab missing-imports/chain/blocked.before ||
    fail "a stalled repair wrote a partial fix" missing-imports/chain/scoped.log

# A program with compile-time code (compile-time.ab): the fix away from its `#` sites is applied, the one inside a site is left.
cp "$cases/compile-time.ab" ct.ab
"$compiler" fix ct.ab --write > ct.log 2>&1 || fail "compile-time code failed" ct.log
cmp -s ct.ab "$cases/compile-time.expected.ab" || { diff ct.ab "$cases/compile-time.expected.ab" || true; fail "compile-time code: not compile-time.expected.ab" ct.log; }
grep -q "^skipped W_REDUNDANT_CONVERSION .*ct.ab:8: graph analysis is incomplete" ct.log || fail "compile-time code: the fix inside a # site was not left" ct.log

# The only remaining edit is skipped. The file itself was checked.
check_status 0 skipped.log ct.ab
grep -q '^skipped W_REDUNDANT_CONVERSION ' skipped.log || fail "expected a skipped edit" skipped.log

# Code run at compile time (subparser/): `named` in word.ab runs inside `$word`, which the analysis does not expand, so its
# fix is left; the one in main.ab is applied.
rm -rf subparser
cp -r "$cases/subparser" subparser
"$compiler" fix subparser --write > subparser.log 2>&1 || fail "a subparser failed" subparser.log
for file in main word; do
    cmp -s "subparser/$file.ab" "$cases/subparser.expected/$file.ab" || { diff "subparser/$file.ab" "$cases/subparser.expected/$file.ab" || true; fail "a subparser: $file.ab is not subparser.expected/$file.ab" subparser.log; }
done
grep -q "^skipped W_SIZE_COMPARISON .*word.ab:6: the code runs at compile time" subparser.log || fail "a subparser: the fix in code run at compile time was not left" subparser.log

for program in "$cases/existing.ab" main.ab "$cases/size.ab" size.ab "$cases/logical.ab" logical.ab "$cases/bytes.ab" bytes.ab "$cases/copy.ab" copy.ab "$cases/positional.ab" positional.ab "$cases/ladder.ab" ladder.ab "$cases/ladder-comment.ab" ladder-comment.ab "$cases/ladder-or.ab" ladder-or.ab ladder-unhandled.ab "$cases/annotation.ab" annotation.ab "$cases/index.ab" index.ab folder/main.ab folder/other.ab "$cases/compile-time.ab" ct.ab "$cases/subparser/main.ab" subparser/main.ab; do
    "$compiler" build "$program" -o program > build.log 2>&1 || fail "$program did not build" build.log
    set +e
    ./program
    status=$?
    set -e
    [[ $status -eq 42 ]] || fail "$program exited $status, not 42"
done
# A tail fallback, a nullable member guard, and a literal interface override
# apply together and keep the negative cases in the same fixture.
"$compiler" fix --list > checked-list.log 2>&1 || fail "checked fix registry failed" checked-list.log
grep -q '^W_GUARDED_LAST ' checked-list.log && grep -q '^W_REDUNDANT_INTERFACE_OVERRIDE ' checked-list.log &&
    ! grep -q '^W_MAP_ENTRIES ' checked-list.log || fail "wrong checked fixes in default registry" checked-list.log
cp "$cases/checked-idioms.ab" checked-idioms.ab
checked_codes=(--only W_NULLABLE_EARLY_EXIT,W_GUARDED_LAST,W_REDUNDANT_INTERFACE_OVERRIDE)
"$compiler" fix checked-idioms.ab "${checked_codes[@]}" --write > checked-idioms.log 2>&1 ||
    fail "checked idioms failed" checked-idioms.log
cmp -s checked-idioms.ab "$cases/checked-idioms.expected.ab" ||
    { diff -u "$cases/checked-idioms.expected.ab" checked-idioms.ab || true; fail "wrong checked idiom edits" checked-idioms.log; }
for code in W_NULLABLE_EARLY_EXIT W_GUARDED_LAST W_REDUNDANT_INTERFACE_OVERRIDE; do
    count=1
    if [[ $code == W_GUARDED_LAST ]]; then count=3; fi
    grep -qF "$code $count" checked-idioms.log || fail "$code: expected $count rewrite(s)" checked-idioms.log
    cp "$cases/checked-idioms.ab" "control-$code.ab"
    ABLA_FIX_CONTROL=parse "$compiler" fix "control-$code.ab" --only "$code" --write > "control-$code.log" 2>&1 ||
        fail "$code: parse control failed" "control-$code.log"
    grep -q "^skipped $code .*the edited text does not parse to the same program" "control-$code.log" &&
        cmp -s "control-$code.ab" "$cases/checked-idioms.ab" || fail "$code: malformed edit accepted" "control-$code.log"
done
cp "$cases/checked-idioms.ab" original-idioms.ab
for program in original-idioms checked-idioms; do
    "$compiler" run "$program.ab" > "$program.run.log" 2>&1 ||
        fail "$program: runtime behavior differs" "$program.run.log"
done

# The new collection and numeric rewrites are available on an unfiltered
# run, even if a rewrite is what makes a standard import used.
mkdir collection
cp "$cases/collection-rewrites.ab" collection/main.ab
collection_codes=W_ARRAY_REMOVE_LAST,W_FILLED_ARRAY,W_INTEGER_CLAMP,W_HEX_ENCODE
"$compiler" fix collection/main.ab --write > collection/default.log 2>&1 ||
    fail "default collection fixes failed" collection/default.log
for row in W_ARRAY_REMOVE_LAST:2 W_FILLED_ARRAY:7 W_INTEGER_CLAMP:4 W_HEX_ENCODE:1; do
    code=${row%:*}
    count=${row#*:}
    grep -qF "$code $count" collection/default.log || fail "$code: wrong default fix count" collection/default.log
    cp "$cases/collection-rewrites.ab" collection/main.ab
    ABLA_FIX_CONTROL=parse "$compiler" fix collection/main.ab --only "$code" --write > "collection/$code.log" 2>&1 ||
        fail "$code: parse control failed" "collection/$code.log"
    grep -q "^skipped $code .*the edited text does not parse to the same program" "collection/$code.log" &&
        cmp -s collection/main.ab "$cases/collection-rewrites.ab" ||
        fail "$code: malformed edit accepted" "collection/$code.log"
done
cp "$cases/collection-rewrites.ab" collection/main.ab
"$compiler" fix collection/main.ab --only "$collection_codes" --write > collection/selected.log 2>&1 ||
    fail "selected collection fixes failed" collection/selected.log
cmp -s collection/main.ab "$cases/collection-rewrites.expected.ab" ||
    { diff -u "$cases/collection-rewrites.expected.ab" collection/main.ab || true; fail "wrong collection edits" collection/selected.log; }
for program in "$cases/collection-rewrites.ab" collection/main.ab; do
    "$compiler" run "$program" > collection/run.log 2>&1 || fail "$program: collection semantics differ" collection/run.log
done

# An alias is not permission to insert an unqualified call. The same
# shape in a kernel must remain in the kernel's supported subset.
cat > collection/unavailable.ab <<'PROGRAM'
import "abla/math" as math
fun main: int {
    val v = math.min(42, 3)
    if (v < 0) 0 else if (v > 10) 10 else v
}
PROGRAM
cat > collection/kernel.ab <<'PROGRAM'
import "abla/math"
import "abla/kernel"

@kernel
fun clampLane(out: KernelU32Buffer, v: int) {
    val bounded = if (v < 0) 0 else if (v > 10) 10 else v
    out.store(0, bounded)
}

fun main {}
PROGRAM
for name in unavailable kernel; do
    "$compiler" fix "collection/$name.ab" --only W_INTEGER_CLAMP > "collection/$name.log" 2>&1 &&
        grep -qF 'would apply 0 fix(es)' "collection/$name.log" ||
        fail "$name: offered a clamp rewrite or could not analyze" "collection/$name.log"
done

echo "fix: checked rewrites preserve the tested programs and reject planted invalid edits"
